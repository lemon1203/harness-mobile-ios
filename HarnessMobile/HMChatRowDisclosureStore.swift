// 时间线行内展开状态外置：官方过程组 open、思考/工具/重试行 expanded、活动组 choice、图片网格、轮次折叠（build 136 Wave1-A）。
import Foundation
import SwiftUI

/// 行内状态的稳定 key 生成（会话作用域 + 消息/步骤/组稳定 id）。
/// **不要**用行下标或 `UUID()`：每次列表 apply 产生新 key 会丢状态并造成无效刷新。
enum HMChatRowDisclosureKey {
    /// 官方过程组展开（`OfficialProcessGroup.id`：`turn-ordinal-firstID`，同轮内稳定）。
    static func processGroupOpen(scope: String, groupID: String) -> String {
        "official.group.open|\(scope)|\(groupID)"
    }

    /// 官方思考行展开（`ConversationActivityStep.id`：`think:turn:seq:index` 等稳定身份）。
    static func reasoningExpanded(scope: String, stepID: String) -> String {
        "official.reasoning.expanded|\(scope)|\(stepID)"
    }

    /// 官方工具行展开（`ConversationActivityStep.id`：`tool:<callId>` 等）。
    static func toolExpanded(scope: String, stepID: String) -> String {
        "official.tool.expanded|\(scope)|\(stepID)"
    }

    /// 官方重试链展开（`OfficialRetryChain.retryId`）。
    static func retryExpanded(scope: String, retryID: String) -> String {
        "official.retry.expanded|\(scope)|\(retryID)"
    }

    /// 行内活动组（富行/MessageBubble）的手动展开选择：按消息 id 稳定（旧 `@State` 随行身份存活）。
    static func activityChoice(scope: String, messageID: UUID) -> String {
        "activity.choice|\(scope)|\(messageID.uuidString)"
    }

    /// 用户多图网格展开（`ConversationMessageRowView.imagesExpanded`）。
    static func imagesExpanded(scope: String, messageID: UUID) -> String {
        "images.expanded|\(scope)|\(messageID.uuidString)"
    }

    /// 官方轮次总折叠选择：与 `ChatView.officialTurnChoices` 旧 key 完全同口径（`"sessionKey|turn"`）。
    static func turnChoice(scope: String, turn: Int) -> String {
        "\(scope)|\(turn)"
    }
}

/// 时间线行内展开状态外置（build 136 Wave1-A）。
///
/// 旧 SwiftUI 时间线把行内状态放在各视图 `@State` 里，靠 `ForEach` 稳定 id 维持行身份；
/// UIKit 列表（`UIHostingConfiguration` cell 复用/重排）下 `@State` 会随 cell 身份丢失或串行。
/// 本 store 按稳定字符串 key 保存这些状态，由时间线容器（Wave 2 的 `HMChatTimelineListBridge` /
/// ChatView 集成层）持有，切会话时 `reset()`。
///
/// 三类状态（均 `@Published`：写入会让正在观察本 store 的行视图重算 body，行内切换立即生效）：
/// - `flags`：Bool 开关（过程组 open、思考/工具/重试行 expanded、图片网格 imagesExpanded）；
/// - `choices`：三态 `Bool?`（行内活动组 activityChoice：缺省 = 跟随 AppSettings 默认，与旧 `@State var activityChoice: Bool?` 同义）；
/// - `turnChoices`：官方轮次总折叠（`"sessionKey|turn" -> Bool`，与 `ChatView.officialTurnChoices` 同口径）。
///
/// 兼容性：旧路径不创建/不观察本 store（`disclosure == nil`），各视图继续用内部 `@State`，行为不变。
/// 观察粒度：可见行视图各自 `@ObservedObject` 本 store，任一 key 写入会让可见行各重算一次 body
/// （SwiftUI diff 只重画变化部分）；key 稳定所以不会因列表 apply 产生额外刷新。
@MainActor
final class HMChatRowDisclosureStore: ObservableObject {
    /// Bool 开关（未写入时由 `binding(for:defaultValue:)` 的默认值决定，缺省 false）。
    @Published private(set) var flags: [String: Bool] = [:]
    /// 三态选择：存在即用户显式选择；缺省 = 跟随默认（nil）。
    @Published private(set) var choices: [String: Bool] = [:]
    /// 官方轮次总折叠（`"sessionKey|turn"` → 用户显式展开/收起）。
    @Published private(set) var turnChoices: [String: Bool] = [:]

    /// 行内揭示状态盒缓存（按消息 id；非 `@Published`，不驱动视图失效）。
    /// Wave 2 给 `HMMarkdownText` 增加外部 `revealBox` 注入参数后，可用 `revealBox(for:)` 让流式揭示进度
    /// 在 cell 复用/重排后继续（本任务不改 MarkdownView，仅提供缓存接口）。
    private var revealBoxes: [String: HMStreamRevealBox] = [:]

    init() {}

    // MARK: - Bool 开关（过程组 / 思考 / 工具 / 重试 / 图片网格）

    /// 读取 Bool 开关（未写入时返回默认值；不会写入字典）。
    func flag(for key: String, defaultValue: Bool = false) -> Bool {
        flags[key] ?? defaultValue
    }

    /// 写入 Bool 开关（与当前生效值相同则不写、不发布，避免无效刷新）。
    func setFlag(_ value: Bool, for key: String, defaultValue: Bool = false) {
        guard (flags[key] ?? defaultValue) != value else { return }
        flags[key] = value
    }

    /// SwiftUI 绑定：`get = flags[key] ?? defaultValue`，`set` 写入（同值不发布）。
    func binding(for key: String, defaultValue: Bool = false) -> Binding<Bool> {
        Binding(
            get: { self.flags[key] ?? defaultValue },
            set: { newValue in
                let current = self.flags[key] ?? defaultValue
                guard current != newValue else { return }
                self.flags[key] = newValue
            }
        )
    }

    /// `binding(for:defaultValue:)` 的语义别名（行内状态都是默认折叠/收起 = false）。
    func flagBinding(for key: String, defaultValue: Bool = false) -> Binding<Bool> {
        binding(for: key, defaultValue: defaultValue)
    }

    // MARK: - 三态选择（行内活动组 activityChoice）

    /// 读取三态选择（nil = 跟随默认）。
    func choice(for key: String) -> Bool? {
        choices[key]
    }

    /// 写入三态选择（nil 删除 key → 回到默认）。
    func setChoice(_ value: Bool?, for key: String) {
        if let value {
            guard choices[key] != value else { return }
            choices[key] = value
        } else {
            guard choices[key] != nil else { return }
            choices.removeValue(forKey: key)
        }
    }

    /// SwiftUI 绑定：`Binding<Bool?>`（旧 `ConversationRowHost` / `MessageBubble` 的 `@State activityChoice` 外置版）。
    func choiceBinding(for key: String) -> Binding<Bool?> {
        Binding(
            get: { self.choices[key] },
            set: { newValue in
                if let newValue {
                    guard self.choices[key] != newValue else { return }
                    self.choices[key] = newValue
                } else {
                    guard self.choices[key] != nil else { return }
                    self.choices.removeValue(forKey: key)
                }
            }
        )
    }

    // MARK: - 官方轮次总折叠（officialTurnChoices）

    /// 读取某 key 的显式轮次折叠选择（nil = 跟随官方默认）。
    func turnChoice(for key: String) -> Bool? {
        turnChoices[key]
    }

    /// 写入某 key 的轮次折叠选择（nil 删除 key → 回到默认）。
    func setTurnChoice(_ value: Bool?, for key: String) {
        if let value { turnChoices[key] = value } else { turnChoices.removeValue(forKey: key) }
    }

    /// 单 key 绑定（与旧 `ChatView.officialChoiceBinding(for:)` 同义）。
    func turnChoiceBinding(for key: String) -> Binding<Bool?> {
        Binding(
            get: { self.turnChoices[key] },
            set: { newValue in
                if let newValue { self.turnChoices[key] = newValue }
                else { self.turnChoices.removeValue(forKey: key) }
            }
        )
    }

    /// 整表绑定（`"sessionKey|turn" -> Bool`）：`ChatTimelineRowContentView` 默认用它读/写轮次折叠选择；
    /// 写入即 `@Published` → 观察本 store 的行重算 context（等价旧 ChatView `@State officialTurnChoices` 触发整表重算）。
    var turnChoicesBinding: Binding<[String: Bool]> {
        Binding(
            get: { self.turnChoices },
            set: { self.turnChoices = $0 }
        )
    }

    // MARK: - 揭示状态盒缓存（可选；Wave 2 注入 HMMarkdownText 用）

    /// 取/建某消息的揭示状态盒（引用语义：同一消息跨 cell 复用保持同一实例，不重置逐字进度）。
    func revealBox(for messageID: String) -> HMStreamRevealBox {
        if let existing = revealBoxes[messageID] { return existing }
        let box = HMStreamRevealBox()
        revealBoxes[messageID] = box
        return box
    }

    /// 只保留给定消息的揭示盒（消息回收/窗口裁剪后清理，避免无限增长）。
    func pruneRevealBoxes(keeping messageIDs: Set<String>) {
        guard !revealBoxes.isEmpty else { return }
        revealBoxes = revealBoxes.filter { messageIDs.contains($0.key) }
    }

    // MARK: - 生命周期

    /// 清空全部行内状态（切会话 / 时间线 reset 时调用；空字典不发布，避免无谓刷新）。
    func reset() {
        if !flags.isEmpty { flags.removeAll() }
        if !choices.isEmpty { choices.removeAll() }
        if !turnChoices.isEmpty { turnChoices.removeAll() }
        revealBoxes.removeAll()
    }
}
