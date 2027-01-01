import Foundation
// check.py 的 import 白名单不含 XCTest（本批不改 check.py）：与 HMStreamRevealTests 相同，
// 用 `@preconcurrency import`（合法 Swift / SE-0337，Swift 5 模式下仅降级并发诊断）。
// 背景见 docs/xctest-plan.md §7。
@preconcurrency import XCTest

/// HMMarkdownParser（build 130）：块解析纯函数 + 检查点/增量续解析 + 首帧解析策略。
/// 源码直接编入测试 target（unhosted），不启动 app 进程、不依赖 UIKit 运行态。
final class HMMarkdownParseTests: XCTestCase {
    /// 等价性语料：覆盖段落/标题/列表/任务/引用/围栏/表格/分隔线/续行/CRLF 与未闭合构造。
    private let corpus: [String] = [
        "",
        "hello",
        "你好，世界！",
        "第一段。\n\n第二段。",
        "第一段。\n第二段续行",
        "# 标题\n\n正文 **粗体** 和 `code`。",
        "## H2\n段落\n### H3\n\n- a\n- b\n  - c\n1. one\n2. two\n",
        "- [ ] todo\n- [x] done\n- [~] doing\n",
        "> 引用一\n> 引用二\n\n> 第二段引用",
        "```swift\nlet x = 1\nprint(x)\n```\n\n结束。",
        "前言\n\n```python\nunclosed fence\nline2",
        "~~~js\nconst a = 1;\n~~~",
        "| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |\n\n尾巴",
        "intro\n\n| a | b |\n|:-|-:|\n| `x|y` | **b** |",
        "| a | b |\n|---|---|\n| only |",
        "---\n\n***\n\n___",
        "段落一\n\n---\n\n段落二\n\n1. first\n   续行\n2. second\n\n结尾",
        "1) paren\n2) paren2",
        "混合\n\n- 列表\n  续行 **粗体**\n\n  松散段\n\n> 引用\n\n# 标题\n\n`inline` [link](https://x.y)\n",
        "tab\t缩进\n\n\t- tab item\n\t- b",
        "  - nested\n    - deeper\n- top\n",
        "**bold**\n\n*em*\n\n~~del~~\n",
        "| h |\n|---|\n| `a\\|b` |\n| c\\\\|d |",
        "line with trailing spaces   \n\nnext\n",
        "a\n\n\n\nb\n\n\n",
        "no newline at end",
        "```\ncode\n~~~\nstill code\n```",
        "|a|\n|-|\n|x|\ny",
        "- item\ncontinuation line\n- item2",
        "# h1\n## h2\n#### h4\n#nospace\n####### seven",
        "> q1\n> - not a list\n>> nested",
        "a\r\nb\r\n\r\nc\r\n",
        "混合 CRLF\r\n\r\n> q\r\n\r\n```\r\ncode\r\n```\r\n\r\ntail"
    ]

    // MARK: - 归一化

    func testNormalizeLineEndings() {
        XCTAssertEqual(HMMarkdownParser.normalize("a\r\nb\rc\nd"), "a\nb\nc\nd")
        XCTAssertEqual(HMMarkdownParser.normalize("a\r\n\r\nb"), "a\n\nb")
        XCTAssertEqual(HMMarkdownParser.normalize("无换行"), "无换行")
        XCTAssertEqual(HMMarkdownParser.normalize(""), "")
        // CRLF 归一化后解析与 LF 文本一致。
        XCTAssertEqual(HMMarkdownParser.parse("a\r\n\r\nb"), HMMarkdownParser.parse("a\n\nb"))
    }

    // MARK: - 块解析（行为与 build 129 一致）

    func testParseBlocksCoverage() {
        XCTAssertEqual(HMMarkdownParser.parse("### H3\n\n段落"), [.heading(level: 3, text: "H3"), .paragraph("段落")])
        XCTAssertEqual(HMMarkdownParser.parse("> q1\n> q2\n\n> q3"), [.quote("q1\nq2"), .quote("q3")])
        XCTAssertEqual(HMMarkdownParser.parse("```swift\nlet x = 1\n```"),
                       [.code(language: "swift", content: "let x = 1")])
        XCTAssertEqual(HMMarkdownParser.parse("~~~js\nconst a = 1;\n~~~"),
                       [.code(language: "js", content: "const a = 1;")])
        // 未闭合围栏：按代码块处理直到 EOF。
        XCTAssertEqual(HMMarkdownParser.parse("~~~\nunclosed"), [.code(language: "", content: "unclosed")])
        XCTAssertEqual(HMMarkdownParser.parse("---\n\n***\n\n___"), [.rule, .rule, .rule])
        // 列表层级：缩进栈 + 最多 3 级；前导空格 1 / Tab 4。
        XCTAssertEqual(HMMarkdownParser.parse("  - nested\n    - deeper\n- top"),
                       [.bullet(level: 0, text: "nested"), .bullet(level: 1, text: "deeper"),
                        .bullet(level: 0, text: "top")])
        XCTAssertEqual(HMMarkdownParser.parse("1) paren\n2) paren2"),
                       [.ordered(level: 0, marker: "1)", text: "paren"),
                        .ordered(level: 0, marker: "2)", text: "paren2")])
        XCTAssertEqual(HMMarkdownParser.parse("- [ ] todo\n- [x] done\n- [~] doing\n"),
                       [.task(level: 0, state: .open, text: "todo"),
                        .task(level: 0, state: .done, text: "done"),
                        .task(level: 0, state: .active, text: "doing")])
        XCTAssertEqual(HMMarkdownParser.parse("- a\n  续行 **粗体**\n- b"),
                       [.bullet(level: 0, text: "a\n  续行 **粗体**"), .bullet(level: 0, text: "b")])
        // 非缩进的普通块结束列表层级；缩进续行仍属于当前列表项。
        XCTAssertEqual(HMMarkdownParser.parse("a\nb\n\nc"), [.paragraph("a\nb"), .paragraph("c")])
        XCTAssertEqual(HMMarkdownParser.parse("a\n\n> q\n\n- i\n- j\n\ntail"),
                       [.paragraph("a"), .quote("q"), .bullet(level: 0, text: "i"),
                        .bullet(level: 0, text: "j"), .paragraph("tail")])
        // 标题必须 `#` 后跟空白；超过 6 个 `#` 不是标题。
        XCTAssertEqual(HMMarkdownParser.parse("#nospace"), [.paragraph("#nospace")])
        XCTAssertEqual(HMMarkdownParser.parse("####### seven"), [.paragraph("####### seven")])
    }

    func testParseTablesAndEscapes() {
        XCTAssertEqual(HMMarkdownParser.parse("intro\n\n| a | b |\n|:-|-:|\n| `x|y` | **b** |"),
                       [.paragraph("intro"),
                        .table(header: ["a", "b"], rows: [["`x|y`", "**b**"]])])
        // 闭合成对的反引号代码段内 `\|` 不拆列；偶数个反斜杠后的 `|` 是真实列分隔符（列数按表头裁剪）。
        XCTAssertEqual(HMMarkdownParser.parse("| h |\n|---|\n| `a\\|b` |\n| c\\\\|d |"),
                       [.table(header: ["h"], rows: [["`a|b`"], ["c\\\\"]])])
        // 缺列补空、多列裁剪到表头列数。
        XCTAssertEqual(HMMarkdownParser.parse("| a | b |\n|---|---|\n| only |"),
                       [.table(header: ["a", "b"], rows: [["only", ""]])])
    }

    // MARK: - 检查点（稳定边界）

    func testCheckpointStopsBeforeMutableTrailingLine() {
        // 末行可能被追加改写 → 不能在末行记录检查点（即使段落已 flush）。
        let single = HMMarkdownParser.parseResult("p1\n\np2")
        XCTAssertEqual(single.checkpoint, HMMarkdownParseCheckpoint(
            lineIndex: 0, utf8Offset: 0, blocks: [], listIndents: [], listLevel: 0))
        // 有尾换行时第二行不再是末行：检查点落在第二段起点（前缀块 [p1] 已确定）。
        let trailingNewline = HMMarkdownParser.parseResult("p1\n\np2\n")
        XCTAssertEqual(trailingNewline.checkpoint.lineIndex, 2)
        XCTAssertEqual(trailingNewline.checkpoint.utf8Offset, 4)
        XCTAssertEqual(trailingNewline.checkpoint.blocks, [.paragraph("p1")])
        XCTAssertEqual(trailingNewline.blocks, [.paragraph("p1"), .paragraph("p2")])
        // 标题 / 引用 / 列表：自闭合块也要等它不再是末行。
        XCTAssertEqual(HMMarkdownParser.parseResult("## Hi\n").checkpoint.lineIndex, 0)
        let headingClosed = HMMarkdownParser.parseResult("## Hi\n\n")
        XCTAssertEqual(headingClosed.checkpoint.lineIndex, 1)
        XCTAssertEqual(headingClosed.checkpoint.utf8Offset, 6)
        XCTAssertEqual(headingClosed.checkpoint.blocks, [.heading(level: 2, text: "Hi")])
        XCTAssertEqual(HMMarkdownParser.parseResult("p1\n\n> quote").checkpoint.lineIndex, 0)
        // 多字节：UTF-8 偏移按字节计（“第一段。” 4 字 × 3 字节 = 12，+ 两个换行 = 14）。
        let chinese = HMMarkdownParser.parseResult("第一段。\n\n第二段。\n")
        XCTAssertEqual(chinese.checkpoint.lineIndex, 2)
        XCTAssertEqual(chinese.checkpoint.utf8Offset, 14)
        XCTAssertEqual(chinese.checkpoint.blocks, [.paragraph("第一段。")])
    }

    func testCheckpointPreservesListIndentState() {
        // 空行不清列表层级：检查点必须带 listIndents / listLevel（- c 续在 0 级）。
        let closed = HMMarkdownParser.parseResult("- a\n- b\n\n- c\n")
        XCTAssertEqual(closed.checkpoint.lineIndex, 3)
        XCTAssertEqual(closed.checkpoint.utf8Offset, 9)
        XCTAssertEqual(closed.checkpoint.blocks, [.bullet(level: 0, text: "a"), .bullet(level: 0, text: "b")])
        XCTAssertEqual(closed.checkpoint.listIndents, [0])
        XCTAssertEqual(closed.checkpoint.listLevel, 0)
        XCTAssertEqual(closed.blocks, [.bullet(level: 0, text: "a"), .bullet(level: 0, text: "b"),
                                       .bullet(level: 0, text: "c")])
        // 列表未闭合（末行是列表项）→ 回退到 0 整段。
        XCTAssertEqual(HMMarkdownParser.parseResult("- a\n- b\n\n- c").checkpoint.lineIndex, 0)
        // 续解析保持列表层级：追加更深缩进的项不会回到 0 级。
        let resumed = HMMarkdownParser.parseResult(
            normalized: "- a\n- b\n\n- c\n  - d\n", resuming: closed.checkpoint)
        XCTAssertEqual(resumed.blocks, [.bullet(level: 0, text: "a"), .bullet(level: 0, text: "b"),
                                        .bullet(level: 0, text: "c"), .bullet(level: 1, text: "d")])
    }

    func testCheckpointBeforeUnclosedFenceTableAndQuote() {
        // 未闭合围栏：回退到围栏起点，已确定的段落前缀复用。
        let fence = HMMarkdownParser.parseResult("p1\n\n```swift\ncode")
        XCTAssertEqual(fence.checkpoint.lineIndex, 2)
        XCTAssertEqual(fence.checkpoint.utf8Offset, 4)
        XCTAssertEqual(fence.checkpoint.blocks, [.paragraph("p1")])
        XCTAssertEqual(fence.blocks, [.paragraph("p1"), .code(language: "swift", content: "code")])
        let fenceClosed = HMMarkdownParser.parseResult(
            normalized: "p1\n\n```swift\ncode\n```\n\nafter", resuming: fence.checkpoint)
        XCTAssertEqual(fenceClosed.blocks, [.paragraph("p1"), .code(language: "swift", content: "code"),
                                            .paragraph("after")])

        // 未闭合表格：回退到表头行；追加行后重新成表。
        let table = HMMarkdownParser.parseResult("intro\n\n| a | b |\n|---|---|\n| 1 | 2 |")
        XCTAssertEqual(table.checkpoint.lineIndex, 2)
        XCTAssertEqual(table.checkpoint.utf8Offset, 7)
        XCTAssertEqual(table.checkpoint.blocks, [.paragraph("intro")])
        let tableGrown = HMMarkdownParser.parseResult(
            normalized: "intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |", resuming: table.checkpoint)
        XCTAssertEqual(tableGrown.blocks, [.paragraph("intro"),
                                           .table(header: ["a", "b"], rows: [["1", "2"], ["3", "4"]])])

        // 已闭合围栏后的空行是稳定边界（前缀含 code 块）。
        let closedFence = HMMarkdownParser.parseResult("p1\n\n```\ncode\n```\n\np2")
        XCTAssertEqual(closedFence.checkpoint.lineIndex, 5)
        XCTAssertEqual(closedFence.checkpoint.utf8Offset, 17)
        XCTAssertEqual(closedFence.checkpoint.blocks,
                       [.paragraph("p1"), .code(language: "", content: "code")])
    }

    /// 回归：只由 EOF 截断的连续引用，不能在「引用之后」记录检查点（新文本把引用续上时会被错误拆成两块）。
    func testQuoteTerminatedByEOFIsNotACheckpointBoundary() {
        let prefix = "> 引用一\n"
        let cp = HMMarkdownParser.parseResult(prefix).checkpoint
        XCTAssertEqual(cp.lineIndex, 0)
        XCTAssertEqual(cp.blocks, [])
        let grown = "> 引用一\n> 引用二\n\n> 第三段"
        let resumed = HMMarkdownParser.parseResult(normalized: grown, resuming: cp)
        XCTAssertEqual(resumed.blocks, HMMarkdownParser.parse(grown))
        XCTAssertEqual(resumed.blocks, [.quote("引用一\n引用二"), .quote("第三段")])

        // 有尾换行时引用起点本身可作检查点（引用是末行的唯一构造，前缀段落已确定）。
        let withNewline = HMMarkdownParser.parseResult("p1\n\n> q\n")
        XCTAssertEqual(withNewline.checkpoint.lineIndex, 2)
        XCTAssertEqual(withNewline.checkpoint.utf8Offset, 4)
        XCTAssertEqual(withNewline.checkpoint.blocks, [.paragraph("p1")])
        let grownQuote = "p1\n\n> q\n> r\n\n```\ncode\n```\n\ntail"
        XCTAssertEqual(HMMarkdownParser.parseResult(normalized: grownQuote, resuming: withNewline.checkpoint).blocks,
                       HMMarkdownParser.parse(grownQuote))
    }

    // MARK: - 等价性（增量续解析 == 整段 parse）

    func testResumedParseMatchesFullParseForEveryPrefix() {
        for sample in corpus {
            let normalized = HMMarkdownParser.normalize(sample)
            let full = HMMarkdownParser.parseResult(sample)
            XCTAssertEqual(full.blocks, HMMarkdownParser.parse(sample))
            for length in 0...sample.count {
                let prefix = String(sample.prefix(length))
                let checkpoint = HMMarkdownParser.parseResult(prefix).checkpoint
                // 缓存层只在精确 UTF-8 字节前缀成立时才续解析（不能用 String.hasPrefix：它按规范等价比较，
                // NFC/NFD 字节不同也会 true，而续解析按旧字节偏移切尾段）。
                XCTAssertTrue(normalized.utf8.starts(with: HMMarkdownParser.normalize(prefix).utf8),
                              "normalized prefix broken at \(length) of \(sample.debugDescription)")
                let resumed = HMMarkdownParser.parseResult(normalized: normalized, resuming: checkpoint)
                XCTAssertEqual(resumed.blocks, full.blocks,
                               "resume diverged at prefix \(length) of \(sample.debugDescription)")
                // 续解析结果自带的新检查点仍有效（再续一次结果不变，供持续追加链使用）。
                let again = HMMarkdownParser.parseResult(normalized: normalized, resuming: resumed.checkpoint)
                XCTAssertEqual(again.blocks, full.blocks,
                               "chained resume diverged at prefix \(length) of \(sample.debugDescription)")
            }
        }
    }

    func testAppendOneCharacterAtATimeMatchesFullParse() {
        for sample in ["第一段。\n\n第二段 **粗体**。\n\n- 项一\n- 项二\n  续行\n\n> 引用\n\n```swift\nlet a = 1\n```\n\ntail",
                       "> 引用一\n> 引用二\n\n> 第三段\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n结束"] {
            let normalized = HMMarkdownParser.normalize(sample)
            var previousSource = ""
            var checkpoint = HMMarkdownParseCheckpoint.initial
            for length in 1...sample.count {
                let current = String(sample.prefix(length))
                let currentNormalized = HMMarkdownParser.normalize(current)
                let result: HMMarkdownParseResult
                if currentNormalized.utf8.starts(with: previousSource.utf8) {
                    // 流式逐字符追加：缓存层「最近记录是精确 UTF-8 字节前缀」→ 增量续解析。
                    result = HMMarkdownParser.parseResult(normalized: currentNormalized, resuming: checkpoint)
                } else {
                    result = HMMarkdownParser.parseResult(current)
                }
                XCTAssertEqual(result.blocks, HMMarkdownParser.parse(current),
                               "streaming chain diverged at \(length) of \(sample.debugDescription)")
                if length == sample.count {
                    XCTAssertEqual(result.blocks, HMMarkdownParser.parse(normalized),
                                   "streaming chain final result diverged from full parse")
                }
                previousSource = currentNormalized
                checkpoint = result.checkpoint
            }
        }
    }

    // MARK: - 首帧策略（P0-C）

    func testSynchronousColdParseLimitAndPolicy() {
        let limit = HMMarkdownTextPolicy.synchronousColdParseLimit
        XCTAssertGreaterThanOrEqual(limit, 2_000)
        XCTAssertLessThanOrEqual(limit, 8_000)
        XCTAssertTrue(HMMarkdownTextPolicy.allowsSynchronousColdParse(utf8Count: 0))
        XCTAssertTrue(HMMarkdownTextPolicy.allowsSynchronousColdParse(utf8Count: limit))
        XCTAssertFalse(HMMarkdownTextPolicy.allowsSynchronousColdParse(utf8Count: limit + 1))
        // 缓存命中 → 同步（不看大小 / 匹配）。
        XCTAssertEqual(HMMarkdownTextPolicy.parseMode(isCached: true, incrementalMatch: .none,
                                                      utf8Count: 1_000_000, isStreaming: false), .cached)
        XCTAssertEqual(HMMarkdownTextPolicy.parseMode(isCached: true, incrementalMatch: .resumable,
                                                      utf8Count: 10, isStreaming: true), .cached)
        // 有收益的增量前驱（检查点 lineIndex > 0）→ 同步只解析尾段（任何大小 / 流式与否）。
        XCTAssertEqual(HMMarkdownTextPolicy.parseMode(isCached: false, incrementalMatch: .resumable,
                                                      utf8Count: 1_000_000, isStreaming: false), .incremental)
        XCTAssertEqual(HMMarkdownTextPolicy.parseMode(isCached: false, incrementalMatch: .resumable,
                                                      utf8Count: 1_000_000, isStreaming: true), .incremental)
        // 无前缀记录：短文本同步整段；冷长文本 → 后台（流式冷长文本也占位，落地后按首帧从 0 逐字）。
        XCTAssertEqual(HMMarkdownTextPolicy.parseMode(isCached: false, incrementalMatch: .none,
                                                      utf8Count: 0, isStreaming: false), .synchronousFull)
        XCTAssertEqual(HMMarkdownTextPolicy.parseMode(isCached: false, incrementalMatch: .none,
                                                      utf8Count: limit, isStreaming: false), .synchronousFull)
        XCTAssertEqual(HMMarkdownTextPolicy.parseMode(isCached: false, incrementalMatch: .none,
                                                      utf8Count: limit + 1, isStreaming: false), .background)
        XCTAssertEqual(HMMarkdownTextPolicy.parseMode(isCached: false, incrementalMatch: .none,
                                                      utf8Count: limit + 1, isStreaming: true), .background)
        // 仅初始检查点前缀记录（无收益，续解析 == 整段）：非流式冷长文本 → 后台（不绕过 P0-C）；
        // 流式 / 短文本仍同步整段（保证新文本当期进入揭示计划 / 打字机不停）。
        XCTAssertEqual(HMMarkdownTextPolicy.parseMode(isCached: false, incrementalMatch: .initial,
                                                      utf8Count: limit + 1, isStreaming: false), .background)
        XCTAssertEqual(HMMarkdownTextPolicy.parseMode(isCached: false, incrementalMatch: .initial,
                                                      utf8Count: limit + 1, isStreaming: true), .synchronousFull)
        XCTAssertEqual(HMMarkdownTextPolicy.parseMode(isCached: false, incrementalMatch: .initial,
                                                      utf8Count: limit, isStreaming: false), .synchronousFull)
    }
}

/// HMMarkdownBlockCache（build 130）：全文命中 / 增量续解析 / 替换回退 / 后台冷解析落缓存；
/// build 136：流式中间版本（storeInFullCache: false）不写全文缓存（防挤兑历史缓存）+ 落定补写。
final class HMMarkdownBlockCacheTests: XCTestCase {
    func testCachedBlocksHitAfterFullParse() {
        let cache = HMMarkdownBlockCache()
        let text = "你好 **世界**"
        XCTAssertNil(cache.cachedBlocks(for: text))
        let blocks = cache.blocks(for: text)
        XCTAssertEqual(blocks, [.paragraph("你好 **世界**")])
        XCTAssertEqual(cache.cachedBlocks(for: text), blocks)
        XCTAssertEqual(cache.blocks(for: text), blocks)
    }

    func testIncrementalBlocksRequirePrefixPredecessor() {
        let cache = HMMarkdownBlockCache()
        XCTAssertNil(cache.incrementalBlocks(for: "无前驱的冷文本"))
        XCTAssertFalse(cache.canResumeIncrementally(for: "无前驱的冷文本"))
        XCTAssertEqual(cache.incrementalMatch(for: "无前驱的冷文本"), .none)
        // 单段短文本（EOF 结尾）检查点为初始态（lineIndex == 0）→ 前缀记录无收益：.initial，不算可续前驱。
        _ = cache.blocks(for: "前缀。")
        XCTAssertEqual(cache.incrementalMatch(for: "前缀。追加"), .initial)
        XCTAssertFalse(cache.canResumeIncrementally(for: "前缀。追加"))
        XCTAssertFalse(cache.canResumeIncrementally(for: "另一个开头"))
        // .initial 的 incrementalBlocks 等价于整段 parse（无收益，但结果正确）。
        let initialGrown = "前缀。追加\n\n第二段。\n"
        XCTAssertEqual(cache.incrementalBlocks(for: initialGrown), HMMarkdownParser.parse(initialGrown))
        XCTAssertEqual(cache.incrementalBlocks(for: initialGrown),
                       [.paragraph("前缀。追加"), .paragraph("第二段。")])
        // 有收益的前驱：两段 + 尾换行 → 检查点 lineIndex == 2 > 0 → .resumable，只解析尾段。
        XCTAssertEqual(cache.incrementalMatch(for: "前缀。追加\n\n第二段。\n"), .resumable)
        let grown = "前缀。追加\n\n第二段。\n\n第三段。\n"
        XCTAssertEqual(cache.incrementalMatch(for: grown), .resumable)
        XCTAssertTrue(cache.canResumeIncrementally(for: grown))
        let incremental = cache.incrementalBlocks(for: grown)
        XCTAssertEqual(incremental, HMMarkdownParser.parse(grown))
        XCTAssertEqual(incremental, [.paragraph("前缀。追加"), .paragraph("第二段。"), .paragraph("第三段。")])
        XCTAssertEqual(cache.cachedBlocks(for: grown), incremental)
    }

    func testIncrementalBlocksMatchesFullParseOnAppend() {
        let cache = HMMarkdownBlockCache()
        let first = "第一段。\n\n第二段。\n"
        _ = cache.blocks(for: first)
        let grown = first + "\n第三段 **粗体**。\n"
        let incremental = cache.incrementalBlocks(for: grown)
        XCTAssertEqual(incremental, HMMarkdownParser.parse(grown))
        XCTAssertEqual(incremental, [.paragraph("第一段。"), .paragraph("第二段。"),
                                     .paragraph("第三段 **粗体**。")])
        // 已缓存的全文再次请求：同步命中，不再解析（值相等）。
        XCTAssertEqual(cache.blocks(for: grown), incremental)
    }

    func testReplacedTextFallsBackToFullParse() {
        let cache = HMMarkdownBlockCache()
        _ = cache.blocks(for: "> 引用一\n> 引用二\n")
        // 被替换（非前缀追加）→ 不可续；整段解析，不沿用旧文本的块。
        XCTAssertFalse(cache.canResumeIncrementally(for: "- 完全不同的列表\n"))
        let replaced = cache.blocks(for: "- 完全不同的列表\n")
        XCTAssertEqual(replaced, [.bullet(level: 0, text: "完全不同的列表")])
        XCTAssertEqual(replaced, HMMarkdownParser.parse("- 完全不同的列表\n"))
    }

    func testAppendChainThroughCacheMatchesFullParse() {
        let cache = HMMarkdownBlockCache()
        let text = "第一段。\n\n第二段 **粗体** 与 `code`。\n\n```swift\nlet x = 1\n```\n\n- 项一\n- 项二\n  续行\n\n> 引用\n\ntail"
        var prefix = ""
        for character in text {
            prefix.append(character)
            XCTAssertEqual(cache.blocks(for: prefix), HMMarkdownParser.parse(prefix),
                           "cache append chain diverged at \(prefix.debugDescription)")
        }
        XCTAssertEqual(cache.cachedBlocks(for: text), HMMarkdownParser.parse(text))
    }

    func testIncrementalRingEvictsOldRecords() {
        let cache = HMMarkdownBlockCache()
        // 两段 + 尾换行：检查点 lineIndex == 2 > 0（有前缀收益，.resumable 才算可续）。
        for index in 0..<(HMMarkdownBlockCache.maxIncrementalRecords + 2) {
            _ = cache.blocks(for: "段落#\(index)\n\n尾部。\n")
        }
        // 环里只留最近 maxIncrementalRecords 条：最早的两条不可续，最新一条可续。
        XCTAssertEqual(cache.incrementalMatch(for: "段落#0\n\n尾部。\n追加"), .none)
        XCTAssertEqual(cache.incrementalMatch(for: "段落#1\n\n尾部。\n追加"), .none)
        XCTAssertEqual(cache.incrementalMatch(for: "段落#\(HMMarkdownBlockCache.maxIncrementalRecords + 1)\n\n尾部。\n追加"),
                       .resumable)
        XCTAssertGreaterThanOrEqual(HMMarkdownBlockCache.maxIncrementalRecords, 4)
        XCTAssertLessThanOrEqual(HMMarkdownBlockCache.maxIncrementalRecords, 16)
    }

    func testBackgroundParseStoresAndFeedsIncrementalChain() async {
        let cache = HMMarkdownBlockCache()
        let text = String(repeating: "很长的段落，用于后台冷解析。\n\n", count: 80)
        XCTAssertGreaterThan(text.utf8.count, HMMarkdownTextPolicy.synchronousColdParseLimit)
        let first = await cache.parseInBackground(for: text)
        let second = await cache.parseInBackground(for: text)
        XCTAssertEqual(first.blocks, HMMarkdownParser.parse(text))
        XCTAssertEqual(second.blocks, first.blocks)
        XCTAssertEqual(cache.cachedBlocks(for: text), first.blocks)
        // 后台解析结果进增量环：后续追加文本可同步增量续解析，且与整段一致。
        let grown = text + "追加尾段。\n"
        XCTAssertEqual(cache.incrementalBlocks(for: grown), HMMarkdownParser.parse(grown))
    }

    // MARK: - 复核 P2（xiaohuanxiong 第二意见）

    /// P2-A：NFC / NFD 规范等价但 UTF-8 字节不同 → 不得当作字节前缀续解析（旧字节偏移会切进字符中间）。
    func testCanonicalEquivalentPrefixIsNotATextBytePrefix() {
        let cache = HMMarkdownBlockCache()
        let composed = "第一段。\n\n" + String(repeating: "é", count: 5) + "\n\n第二段。\n"
        let decomposed = "第一段。\n\n" + String(repeating: "e\u{0301}", count: 5) + "\n\n第二段。\n\n追加\n"
        // 旧写法 String.hasPrefix 按规范等价比较 → true（正是 bug 的来源）；UTF-8 字节前缀 → false。
        XCTAssertTrue(decomposed.hasPrefix(composed))
        XCTAssertFalse(decomposed.utf8.starts(with: composed.utf8))
        _ = cache.blocks(for: composed)
        // 字节前缀不成立 → 不匹配任何记录：不续解析、不算可续前驱；整段 parse 结果正确。
        XCTAssertEqual(cache.incrementalMatch(for: decomposed), .none)
        XCTAssertFalse(cache.canResumeIncrementally(for: decomposed))
        XCTAssertNil(cache.incrementalBlocks(for: decomposed))
        XCTAssertEqual(cache.blocks(for: decomposed), HMMarkdownParser.parse(decomposed))
        XCTAssertEqual(HMMarkdownParser.parse(decomposed),
                       [.paragraph("第一段。"), .paragraph(String(repeating: "e\u{0301}", count: 5)),
                        .paragraph("第二段。"), .paragraph("追加")])
        // 反向（NFD 记录 → NFC 文本）同样按字节拒绝。
        let cache2 = HMMarkdownBlockCache()
        _ = cache2.blocks(for: decomposed)
        XCTAssertEqual(cache2.incrementalMatch(for: composed), .none)
        XCTAssertEqual(cache2.blocks(for: composed), HMMarkdownParser.parse(composed))
    }

    /// P2-B：空记录不命中原文本；上一条短消息是下一条长回复的字节前缀（检查点初始态）时，
    /// 非流式冷长文本仍回退后台占位（不绕过 P0-C），流式 / 短文本同步整段。
    func testEmptyRecordIgnoredAndInitialCheckpointDoesNotBypassBackground() {
        let cache = HMMarkdownBlockCache()
        _ = cache.blocks(for: "")
        XCTAssertEqual(cache.incrementalMatch(for: "任意冷文本"), .none)
        XCTAssertFalse(cache.canResumeIncrementally(for: "任意冷文本"))
        XCTAssertNil(cache.incrementalBlocks(for: "任意冷文本"))
        // 上一条短消息 "好的"（EOF 结尾 → 初始检查点）是下一条长回复的精确字节前缀。
        _ = cache.blocks(for: "好的")
        let longText = "好的" + String(repeating: "很长的内容。\n\n", count: 400)
        XCTAssertGreaterThan(longText.utf8.count, HMMarkdownTextPolicy.synchronousColdParseLimit)
        XCTAssertEqual(cache.incrementalMatch(for: longText), .initial)
        XCTAssertFalse(cache.canResumeIncrementally(for: longText), "初始检查点无前缀收益，不算可续前驱")
        let mode = HMMarkdownTextPolicy.parseMode(isCached: false, incrementalMatch: cache.incrementalMatch(for: longText),
                                                  utf8Count: longText.utf8.count, isStreaming: false)
        XCTAssertEqual(mode, .background, "非流式冷长文本必须回退后台占位（不被初始检查点记录劫持为同步整段）")
        // 流式仍同步整段：续解析 == 整段 parse。
        XCTAssertEqual(cache.incrementalBlocks(for: longText), HMMarkdownParser.parse(longText))
        // 流式模式下同一输入 → 同步整段（保证当期进入揭示计划）。
        XCTAssertEqual(HMMarkdownTextPolicy.parseMode(isCached: false, incrementalMatch: .initial,
                                                      utf8Count: longText.utf8.count, isStreaming: true), .synchronousFull)
    }

    // MARK: - build 136：流式中间版本不污染全文缓存（防挤兑历史缓存）

    /// build 136：流式中间版本（storeInFullCache: false）只进增量环、不写全文缓存 →
    /// 连续 100 个递增长文本不会把已落定的历史长文本挤出 2MB 全文缓存；环照旧可续解析，收口版本仍写全文缓存。
    func testStreamingIntermediateVersionsDoNotEvictHistoricalFullCache() {
        let cache = HMMarkdownBlockCache()
        // 已落定的历史长回复（40 段，约 5KB）：先写入全文缓存。
        let history = (0..<40).map {
            "历史段落#\($0)：这是一段已经落定的历史回复正文，用于验证全文缓存不会被流式中间版本挤兑掉。\n"
        }.joined(separator: "\n")
        XCTAssertGreaterThan(history.utf8.count, 4_000)
        let historyBlocks = cache.blocks(for: history)
        XCTAssertEqual(historyBlocks, HMMarkdownParser.parse(history))
        XCTAssertEqual(cache.cachedBlocks(for: history), historyBlocks)

        // 模拟流式追加：100 个递增版本，每段约 0.9KB → 中间版本总字节约 4.6MB（远超 2MB 全文缓存上限）；
        // 与 HMMarkdownText.resolveBlocks 的流式分支一致：可续前驱走增量、初始检查点 / 冷文本走整段，
        // 两条路径都传 storeInFullCache: false（只写增量环）。
        let filler = String(repeating: "增量流式正文", count: 50)
        var streamed = ""
        for index in 0..<100 {
            streamed += "流式段落#\(index)：" + filler + "\n\n"
            let match = cache.incrementalMatch(for: streamed)
            let blocks: [HMMarkdownBlock]
            if match == .resumable {
                let incremental = cache.incrementalBlocks(for: streamed, storeInFullCache: false)
                XCTAssertNotNil(incremental, "流式中间版本 #\(index) 应从检查点续解析")
                blocks = incremental ?? []
            } else {
                blocks = cache.fullBlocks(for: streamed, storeInFullCache: false)
            }
            // 每段一个段落：增量结果必须保留全部前缀块；每 10 个版本再与整段 parse 全量对拍（控制用例耗时）。
            XCTAssertEqual(blocks.count, index + 1, "流式中间版本 #\(index) 应保留全部前缀块")
            if index % 10 == 9 || index == 0 {
                XCTAssertEqual(blocks, HMMarkdownParser.parse(streamed),
                               "流式中间版本 #\(index) 解析结果应与整段一致")
            }
            XCTAssertNil(cache.cachedBlocks(for: streamed),
                         "流式中间版本 #\(index) 不得写入全文缓存")
        }
        // 历史长文本仍在全文缓存（没有被 100 个中间版本挤掉）。
        XCTAssertEqual(cache.cachedBlocks(for: history), historyBlocks,
                       "连续 100 个流式中间版本不得挤掉已落定的历史全文缓存")
        // 增量环照旧：最后一个版本仍可续解析，结果与整段一致。
        let grown = streamed + "收口尾段。\n"
        XCTAssertEqual(cache.incrementalMatch(for: grown), .resumable)
        XCTAssertEqual(cache.incrementalBlocks(for: grown), HMMarkdownParser.parse(grown))
        // 收口版本（默认 storeInFullCache = true）写入全文缓存。
        XCTAssertEqual(cache.cachedBlocks(for: grown), HMMarkdownParser.parse(grown))
    }

    /// build 136：流式整段解析（storeInFullCache: false）同样不写全文缓存；落定后 promote 补写全文缓存、
    /// 不动增量环（权威检查点记录保持）；默认参数保持旧语义（写全文缓存）。
    func testStreamingFullBlocksStoreFlagAndPromote() {
        let cache = HMMarkdownBlockCache()
        let text = "第一段。\n\n第二段 **粗体**。\n\n第三段。"
        let blocks = cache.fullBlocks(for: text, storeInFullCache: false)
        XCTAssertEqual(blocks, HMMarkdownParser.parse(text))
        XCTAssertNil(cache.cachedBlocks(for: text), "流式整段解析（storeInFullCache: false）不得写全文缓存")
        // 环照旧：追加文本可续解析。
        let grown = text + "\n\n第四段。\n"
        XCTAssertEqual(cache.incrementalMatch(for: grown), .resumable)
        XCTAssertEqual(cache.incrementalBlocks(for: grown), HMMarkdownParser.parse(grown))
        // 落定后补写全文缓存：命中；环记录不被覆盖（grown 仍可续解析）。
        cache.promoteBlocksToFullCache(blocks, for: text)
        XCTAssertEqual(cache.cachedBlocks(for: text), blocks)
        XCTAssertEqual(cache.incrementalMatch(for: grown), .resumable)
        // 默认参数保持旧语义：写入全文缓存。
        let other = "默认写入。\n\n第二段。\n"
        XCTAssertEqual(cache.fullBlocks(for: other), HMMarkdownParser.parse(other))
        XCTAssertEqual(cache.cachedBlocks(for: other), HMMarkdownParser.parse(other))
    }
}
