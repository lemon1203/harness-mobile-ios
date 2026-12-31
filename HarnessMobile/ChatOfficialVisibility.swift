import Foundation

/// 官方过程折叠下「助手正文可见性」的纯逻辑（无 UI 依赖，可离线回放/单测）。
///
/// 规则：折叠过程只折叠过程项本身，**绝不能吞掉每轮的最终回答**。
/// 背景（build 123 真机反馈「上滑后只剩我的消息 + 过程头 + 大片空白」）：
/// 1. `officialContext` 在 `folded == .final`（默认）或关闭「显示工作过程」且过程折叠时只保留
///    一条助手行（`hideNonFinalReplies`）。最终回复 id 来自 flow / footer 行，但可能指向一条
///    **不在** `assistantIDs` 里的消息（live 草稿 UUID / `turn == nil` 被过滤 / flow 与消息
///    不同步）。此时过滤结果为空 → 该轮**所有**助手行 `EmptyView`：只剩用户气泡。
///    `visibleAssistantIDs` 保证非空 assistantIDs 时至少保留一条真实存在的助手正文行：
///    优先带 footer 的 turn-tail 行（最终回复 + 复制/用量/时间一起可见）→ flow 的最终回复 →
///    本轮最后一条助手正文行。
/// 2. 被隐藏的助手行仍由 `ForEach` 产出（`EmptyView` 外套 padding/onGeometryChange 的行
///    视图），VStack 仍会为它插入 `flowGap` 行距 → 滚动换窗/折叠后累积成大片空白。
///    `visibleRowIDs` 供行列表/绘制登记直接过滤，隐藏行不再占位、不再贡献行距。
enum ChatOfficialVisibility {

    /// 折叠态下应保留可见的助手行 ID。
    /// - 不折叠（展开过程 / folded == .all 且开关打开 / 运行轮）：原样返回全部助手行；
    /// - 折叠：优先 `footerRowID`（带复制/用量/时间的 turn-tail 行），其次 flow 的 `finalReplyID`，
    ///   再回退本轮最后一条助手正文行；`assistantIDs` 为空时返回空（由 user-anchor 分支接管）。
    static func visibleAssistantIDs(assistantIDs: [String],
                                    finalReplyID: String?,
                                    footerRowID: String? = nil,
                                    hideNonFinalReplies: Bool) -> [String] {
        guard hideNonFinalReplies else { return assistantIDs }
        guard !assistantIDs.isEmpty else { return [] }
        if let footerRowID, assistantIDs.contains(footerRowID) { return [footerRowID] }
        if let finalReplyID, assistantIDs.contains(finalReplyID) { return [finalReplyID] }
        if let last = assistantIDs.last { return [last] }
        return assistantIDs
    }

    /// 行 context 是否还有任何可见内容（正文 / 过程头 / 前缀过程 / 后缀过程）。
    static func hasVisibleContent(showCore: Bool,
                                  showHeader: Bool,
                                  showPrefix: Bool,
                                  showSuffix: Bool) -> Bool {
        showCore || showHeader || showPrefix || showSuffix
    }

    /// 纯过程助手行（空正文、无图、非流式、无 turn-tail footer）按官方 hidden 处理：不进列表、不吃行距。
    /// 流式中的实时行 / 带 footer 的最终回复 / 正文或可用图片行一律保留。
    static func isContentlessAssistantRow(text: String, imageCount: Int,
                                          showsFooter: Bool, isStreaming: Bool) -> Bool {
        if isStreaming || showsFooter || imageCount > 0 { return false }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 实际进入行列表/绘制登记的可见行下标（`contextsVisible` 与 rows 同序；nil 表示 legacy 行，恒可见）。
    /// 隐藏行不进入 ForEach：既不再累积 VStack 行距，也不再上报/保留陈旧行几何。
    static func visibleRowIndices(contextsVisible: [Bool?]) -> [Int] {
        contextsVisible.indices.filter { index in
            guard let visible = contextsVisible[index] else { return true }
            return visible
        }
    }

    /// 可见行 ID（`visibleRowIndices` 的 ID 投影；缺省尾部按 legacy 可见处理）。
    static func visibleRowIDs(_ ids: [String], contextsVisible: [Bool?]) -> [String] {
        let padded: [Bool?] = contextsVisible + Array<Bool?>(repeating: nil,
                                                             count: max(0, ids.count - contextsVisible.count))
        return visibleRowIndices(contextsVisible: padded).filter { $0 < ids.count }.map { ids[$0] }
    }

    /// 窗口下沿若落在 turn 中间，把**渲染范围**扩到该 turn 结束，保证该轮最终助手回复行
    /// 始终随其 user 消息一起渲染。只扩渲染范围，`ChatTimelineWindow` 的窗口状态/anchor/gate
    /// 语义不变（渲染尾与窗口尾的同步由调用方按需扩窗）。
    ///
    /// 边界按 **turn** 判定（不是任意 user）：同一 turn 内允许 interleaved/steer 的 user 消息
    /// （`hasInterleavedInput`），它们不结束渲染范围；只有遇到下一条属于别的 turn 的 user
    /// （或 turn == nil 的下一轮 user / 另一个 turn 的非 user 行）才停。
    /// 范围末尾所有消息都没有 turn 时回退按 role：遇到下一条 user 停。
    /// `turns[i]` / `isUser[i]` 与窗口 `ids` 同序。
    static func renderRangeClosingTurn(_ range: Range<Int>,
                                       turns: [Int?],
                                       isUser: [Bool]) -> Range<Int> {
        guard !range.isEmpty, range.lowerBound < turns.count, range.lowerBound < isUser.count else { return range }
        let count = min(turns.count, isUser.count)
        var end = min(range.upperBound, count)
        guard end < count else { return range.lowerBound..<end }
        // 范围末尾所在 turn：取范围内最后一条有 turn 的消息（末行是隐藏/无 turn 行时向前找）。
        var activeTurn: Int?
        var probe = end - 1
        while probe >= range.lowerBound {
            if let turn = turns[probe] { activeTurn = turn; break }
            probe -= 1
        }
        while end < count {
            let isUserRow = isUser[end]
            if let activeTurn {
                if let nextTurn = turns[end] {
                    if nextTurn != activeTurn { break }
                } else if isUserRow {
                    break // 下一轮无 turn 的 user：无法归属，按 role 停
                }
                // 同 turn 的 interleaved user、同 turn 的助手/工具行：继续纳入
            } else if isUserRow {
                break // 范围内完全无 turn 信息：回退按 role
            }
            end += 1
        }
        return range.lowerBound..<end
    }
}
