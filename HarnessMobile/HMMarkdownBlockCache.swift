import Foundation

// HMMarkdownBlockCache.swift — Markdown 块解析缓存：NSCache 全文命中 + 最近增量检查点环 + 后台冷解析去重（线程安全）

/// 块解析缓存条目（解析结果连同续解析检查点）。
final class HMMarkdownBlockCacheBox {
    let result: HMMarkdownParseResult

    init(result: HMMarkdownParseResult) {
        self.result = result
    }
}

/// 增量续解析记录：上一文本（归一化）与其安全边界检查点。
struct HMMarkdownIncrementalRecord: Equatable, Sendable {
    let source: String
    let checkpoint: HMMarkdownParseCheckpoint
}

/// Markdown 块解析缓存（build 130：P0-C + B3）：
/// - 全文缓存：`HMMarkdownParser.parse` 的输出只由源文本决定（纯函数），以源文本为 key；
/// - 增量环：保留最近 `maxIncrementalRecords` 条「旧文本 + 检查点」，新文本以某条旧文本为前缀（追加增长）
///   时从该检查点只解析新增尾段（`HMMarkdownParser.parseResult(normalized:resuming:)`，与整段等价）；
/// - 后台冷解析：`parseInBackground` 用 detached Task 整段解析，同一 text 在途任务共享（去重），
///   结果写回缓存与增量环；与调用方取消无关（文本变化时只取消等待方）；
/// - 线程安全：NSCache 自带线程安全并在内存警告时逐出；环 / 在途表用 NSLock 保护；条数与成本有上限。
/// 测试可创建隔离实例；app 内一律使用 `shared`。
final class HMMarkdownBlockCache: @unchecked Sendable {
    static let shared = HMMarkdownBlockCache()
    /// 最近增量记录环容量：流式追加链的上一文本一定在其中，多条消息并行也有余量。
    static let maxIncrementalRecords = 6

    private struct BackgroundParse {
        let token: Int
        let task: Task<HMMarkdownParseResult, Never>
    }

    private let cache = NSCache<NSString, HMMarkdownBlockCacheBox>()
    private let lock = NSLock()
    private var records: [HMMarkdownIncrementalRecord] = []
    private var inFlight: [String: BackgroundParse] = [:]
    private var nextToken = 0

    init() {
        cache.countLimit = 2048
        cache.totalCostLimit = 2 * 1024 * 1024
    }

    /// 只查全文缓存（不解析）。
    func cachedBlocks(for text: String) -> [HMMarkdownBlock]? {
        cache.object(forKey: text as NSString)?.result.blocks
    }

    /// 同步路径（保留旧 API 语义）：缓存命中 → 返回；否则先试增量（可续前驱，只解析尾段），再退回整段 parse。
    func blocks(for text: String) -> [HMMarkdownBlock] {
        if let hit = cachedBlocks(for: text) { return hit }
        if let incremental = incrementalBlocks(for: text) { return incremental }
        return fullBlocks(for: text)
    }

    /// 冷文本整段同步解析（调用方已确认缓存未命中、无可续前驱）：整段 parse + 写入缓存/增量环。
    /// `storeInFullCache`（build 136）：流式中间版本传 false → 只写增量环、不写全文缓存
    /// （见 `incrementalBlocks` 注释）；收口 / 非流式文本按默认 true 写全文缓存。
    @discardableResult
    func fullBlocks(for text: String, storeInFullCache: Bool = true) -> [HMMarkdownBlock] {
        let result = HMMarkdownParser.parseResult(text)
        store(result, for: text, normalized: HMMarkdownParser.normalize(text), storeInFullCache: storeInFullCache)
        return result.blocks
    }

    /// 当前文本与最近增量记录的匹配结果（纯读）：前缀按**精确 UTF-8 字节**比较（不用 String.hasPrefix：
    /// 后者按 Unicode 规范等价，NFC/NFD 字节不同也会判 true，但续解析按旧字节偏移 checkpoint.utf8Offset
    /// 切尾段 → 规范等价而字节不同会错位）；空 source 记录忽略（空串是任意文本的字节前缀，会绕过 P0-C）。
    /// `.initial`（检查点 lineIndex == 0）没有前缀收益，续解析等于整段；只有 `.resumable` 才算可增量。
    func incrementalMatch(for text: String) -> HMMarkdownIncrementalMatch {
        guard let record = recentRecord(for: HMMarkdownParser.normalize(text)) else { return .none }
        return record.checkpoint.lineIndex > 0 ? .resumable : .initial
    }

    /// 当前文本是否有「可续前驱」：最近某条记录 source 非空、是本文本的精确 UTF-8 字节前缀，且检查点有
    /// 实际前缀收益（lineIndex > 0）。仅 `.initial`（无收益）→ false（不构成可增量）。
    func canResumeIncrementally(for text: String) -> Bool {
        incrementalMatch(for: text) == .resumable
    }

    /// 增量续解析：新文本以最近某条记录为精确字节前缀（追加增长）→ 从该记录的安全边界续解析。
    /// - `.resumable`：只重解析尾段；
    /// - `.initial`：检查点 lineIndex == 0，等价于整段 parse（无收益；调用方通常改走 fullBlocks/后台）；
    /// - 不可续（被替换 / 缩短 / 字节前缀不匹配 / 无记录）→ nil。
    /// - `storeInFullCache`（build 136）：流式中间版本传 false → 只写增量环（下一拍追加仍可续解析），
    ///   不写全文缓存：长回复每个 75ms flush 的中间文本（数 KB～数十 KB × 数十拍）累计远超
    ///   2MB 全文缓存上限，会把已落定历史消息挤出缓存（回看重新解析 / 掉占位）；
    ///   收口（isStreaming == false）/ 非流式文本仍按默认 true 写全文缓存。
    func incrementalBlocks(for text: String, storeInFullCache: Bool = true) -> [HMMarkdownBlock]? {
        let normalized = HMMarkdownParser.normalize(text)
        guard let record = recentRecord(for: normalized) else { return nil }
        let result = HMMarkdownParser.parseResult(normalized: normalized, resuming: record.checkpoint)
        store(result, for: text, normalized: normalized, storeInFullCache: storeInFullCache)
        return result.blocks
    }

    /// 后台冷解析（去重）：同一 text 的在途 detached 任务共享；结果写回缓存 + 增量环。
    /// 文本变化时 `.task(id:)` 只取消等待方；在途解析完成仍入缓存，供后续追加文本同步增量续解析。
    func parseInBackground(for text: String) async -> HMMarkdownParseResult {
        if let hit = cache.object(forKey: text as NSString)?.result { return hit }
        lock.lock()
        if let existing = inFlight[text] {
            lock.unlock()
            let result = await existing.task.value
            store(result, for: text)
            return result
        }
        nextToken += 1
        let token = nextToken
        let task = Task.detached(priority: .userInitiated) {
            HMMarkdownParser.parseResult(text)
        }
        inFlight[text] = BackgroundParse(token: token, task: task)
        lock.unlock()
        let result = await task.value
        store(result, for: text)
        lock.lock()
        if let current = inFlight[text], current.token == token {
            inFlight.removeValue(forKey: text)
        }
        lock.unlock()
        return result
    }

    /// build 136：把已在视图内解析好的 blocks 补写进全文缓存（流式中间版本不写全文缓存，该行落定后补一次，
    /// 使回看 / 重建行直接命中，不退回冷解析占位）。**只写 NSCache 盒子，不动增量环**（环里已有权威检查点记录）；
    /// 盒子里的 checkpoint 仅为占位——全文缓存命中路径只读 `result.blocks`。
    func promoteBlocksToFullCache(_ blocks: [HMMarkdownBlock], for text: String) {
        cache.setObject(HMMarkdownBlockCacheBox(result: HMMarkdownParseResult(blocks: blocks, checkpoint: .initial)),
                        forKey: text as NSString, cost: text.utf8.count + 64)
    }

    /// 写入解析结果：增量环（保留最近若干条文本/检查点）+（默认）全文缓存（按文本字节计成本）。
    /// `storeInFullCache == false`（build 136 流式中间版本）只写增量环、不写全文缓存；环照旧轮转，
    /// 下一拍追加仍能从检查点续解析。收口 / 非流式文本按默认 true 写全文缓存。
    func store(_ result: HMMarkdownParseResult, for text: String, storeInFullCache: Bool = true) {
        store(result, for: text, normalized: HMMarkdownParser.normalize(text), storeInFullCache: storeInFullCache)
    }

    private func store(_ result: HMMarkdownParseResult, for text: String, normalized: String,
                       storeInFullCache: Bool = true) {
        if storeInFullCache {
            cache.setObject(HMMarkdownBlockCacheBox(result: result), forKey: text as NSString, cost: text.utf8.count + 64)
        }
        lock.lock()
        // 同源去重也按字节：String == 是规范等价比较，NFC / NFD 会被当成同一条（字节不同应各留一条）。
        records.removeAll { $0.source.utf8.elementsEqual(normalized.utf8) }
        records.append(HMMarkdownIncrementalRecord(source: normalized, checkpoint: result.checkpoint))
        if records.count > Self.maxIncrementalRecords {
            records.removeFirst(records.count - Self.maxIncrementalRecords)
        }
        lock.unlock()
    }

    /// 最近一条「source 非空 + 精确 UTF-8 字节前缀」的记录（最近优先）。
    /// P2-A：必须按字节比较（Swift String.hasPrefix 是规范等价比较，NFC/NFD 字节不同也 true → 旧字节偏移
    /// 续解析会切在字符中间）；P2-B：空 source 不算前缀（否则任意冷文本都命中为「可增量」在主线程整段解析）；
    /// 初始检查点的记录仍可命中，但由 incrementalMatch 标为 `.initial`（无前缀收益）。
    private func recentRecord(for normalized: String) -> HMMarkdownIncrementalRecord? {
        lock.lock()
        defer { lock.unlock() }
        for record in records.reversed() where !record.source.isEmpty {
            if normalized.utf8.starts(with: record.source.utf8) {
                return record
            }
        }
        return nil
    }
}
