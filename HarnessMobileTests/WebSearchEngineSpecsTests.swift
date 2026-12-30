import Foundation
// XCTest 不在 check.py import 白名单内；@preconcurrency import 为合法 Swift 写法，
// 在 Swift 5 模式下无实际语义影响。详见 docs/xctest-plan.md。
@preconcurrency import XCTest

/// WebSearchEngineSpecs：五个自建引擎规格、顺序归一化（保留已保存顺序、补齐、去重、
/// 丢弃未知引擎）与展示文案。
final class WebSearchEngineSpecsTests: XCTestCase {
    func testCatalogMatchesDefaultOrder() {
        XCTAssertEqual(WebSearchEngineSpecs.defaultOrder, ["tinyfish", "keenable", "anysearch", "baidu", "searxng"])
        XCTAssertEqual(WebSearchEngineSpecs.all.map(\.id), WebSearchEngineSpecs.defaultOrder)
        XCTAssertEqual(WebSearchEngineSpecs.all.count, 5)
    }

    func testNormalizedOrderNilAndEmptyFillDefaults() {
        XCTAssertEqual(WebSearchEngineSpecs.normalizedOrder(nil), WebSearchEngineSpecs.defaultOrder)
        XCTAssertEqual(WebSearchEngineSpecs.normalizedOrder([]), WebSearchEngineSpecs.defaultOrder)
    }

    func testNormalizedOrderKeepsSavedPrefixAndAppendsMissing() {
        XCTAssertEqual(WebSearchEngineSpecs.normalizedOrder(["searxng", "tinyfish"]),
                       ["searxng", "tinyfish", "keenable", "anysearch", "baidu"])
    }

    func testNormalizedOrderDropsUnknownAndDeduplicates() {
        XCTAssertEqual(WebSearchEngineSpecs.normalizedOrder(["nope", "baidu", "baidu"]),
                       ["baidu", "tinyfish", "keenable", "anysearch", "searxng"])
    }

    func testNormalizedOrderFullReorderPreserved() {
        let reversed = Array(WebSearchEngineSpecs.defaultOrder.reversed())
        XCTAssertEqual(WebSearchEngineSpecs.normalizedOrder(reversed), reversed)
    }

    func testNormalizedOrderIdempotent() {
        let raw = ["searxng", "nope", "tinyfish", "searxng"]
        let once = WebSearchEngineSpecs.normalizedOrder(raw)
        XCTAssertEqual(WebSearchEngineSpecs.normalizedOrder(once), once)
    }

    func testSpecLookupAndDisplayTexts() {
        XCTAssertEqual(WebSearchEngineSpecs.spec("tinyfish")?.supportsFetch, true)
        XCTAssertEqual(WebSearchEngineSpecs.spec("baidu")?.supportsFetch, false)
        XCTAssertNil(WebSearchEngineSpecs.spec("nope"))
        XCTAssertEqual(WebSearchEngineSpecs.title(for: "baidu"), "Baidu Qianfan")
        XCTAssertEqual(WebSearchEngineSpecs.title(for: "unknown"), "unknown")
        XCTAssertEqual(WebSearchEngineSpecs.keyField(for: "baidu"), "baiduApiKey")
        XCTAssertNil(WebSearchEngineSpecs.keyField(for: "nope"))
        XCTAssertEqual(WebSearchEngineSpecs.spec("tinyfish")?.capabilityBadge, "搜索 · 抓取")
        XCTAssertEqual(WebSearchEngineSpecs.spec("baidu")?.capabilityBadge, "仅搜索")
        XCTAssertEqual(WebSearchEngineSpecs.spec("baidu")?.keyPlaceholder, "粘贴 Baidu Qianfan API Key")
    }

    func testKeyFieldsByEngine() {
        let fields = WebSearchEngineSpecs.keyFieldsByEngine()
        XCTAssertEqual(fields.count, 5)
        XCTAssertEqual(fields["baidu"], "baiduApiKey")
        XCTAssertEqual(fields["searxng"], "searxngApiKey")
    }
}