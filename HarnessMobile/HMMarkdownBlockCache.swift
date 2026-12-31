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
    @discardableResult
    func fullBlocks(for text: String) -> [HMMarkdownBlock] {
        let result = HMMarkdownParser.parseResult(text)
        store(result, for: text)
        return result.blocks
    }

    /// 当前文本是否有可续前驱（最近某条记录的归一化文本是它的前缀 = 追加增长）。
    func canResumeIncrementally(for text: String) -> Bool {
        recentRecord(for: HMMarkdownParser.normalize(text)) != nil
    }

    /// 增量路径：新文本以最近某条记录的文本为前缀（追加增长）→ 从该记录的安全边界续解析，只重解析尾段。
    /// 不可续（被替换 / 缩短 / 无记录）返回 nil，由调用方决定整段同步或后台解析。
    func incrementalBlocks(for text: String) -> [HMMarkdownBlock]? {
        let normalized = HMMarkdownParser.normalize(text)
        guard let record = recentRecord(for: normalized) else { return nil }
        let result = HMMarkdownParser.parseResult(normalized: normalized, resuming: record.checkpoint)
        store(result, for: text, normalized: normalized)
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

    /// 写入解析结果：全文缓存（按文本字节计成本）+ 增量环（保留最近若干条文本/检查点）。
    func store(_ result: HMMarkdownParseResult, for text: String) {
        store(result, for: text, normalized: HMMarkdownParser.normalize(text))
    }

    private func store(_ result: HMMarkdownParseResult, for text: String, normalized: String) {
        cache.setObject(HMMarkdownBlockCacheBox(result: result), forKey: text as NSString, cost: text.utf8.count + 64)
        lock.lock()
        records.removeAll { $0.source == normalized }
        records.append(HMMarkdownIncrementalRecord(source: normalized, checkpoint: result.checkpoint))
        if records.count > Self.maxIncrementalRecords {
            records.removeFirst(records.count - Self.maxIncrementalRecords)
        }
        lock.unlock()
    }

    private func recentRecord(for normalized: String) -> HMMarkdownIncrementalRecord? {
        lock.lock()
        defer { lock.unlock() }
        for record in records.reversed() where normalized.hasPrefix(record.source) {
            return record
        }
        return nil
    }
}
