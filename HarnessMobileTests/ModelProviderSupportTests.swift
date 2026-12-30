import Foundation
// XCTest 不在 check.py import 白名单内；@preconcurrency import 为合法 Swift 写法，
// 在 Swift 5 模式下无实际语义影响。详见 docs/xctest-plan.md。
@preconcurrency import XCTest

/// ModelCapacity 容量解析/格式化、ProviderModelSchema 档位排序与兜底、
/// ModelProviderSupport 协议限制与保存前校验（官方 M-08 语义）。
final class ModelProviderSupportTests: XCTestCase {
    // MARK: - ModelCapacity.format

    func testFormat() {
        XCTAssertEqual(ModelCapacity.format(0), "0")
        XCTAssertEqual(ModelCapacity.format(-5), "-5")
        XCTAssertEqual(ModelCapacity.format(1000), "1K")
        XCTAssertEqual(ModelCapacity.format(1_000_000), "1M")
        XCTAssertEqual(ModelCapacity.format(2_000_000), "2M")
        XCTAssertEqual(ModelCapacity.format(1500), "1500")
        XCTAssertEqual(ModelCapacity.format(131072), "131072")
    }

    // MARK: - ModelCapacity.parse

    func testParseEmpty() {
        XCTAssertEqual(ModelCapacity.parse(""), .empty)
        XCTAssertEqual(ModelCapacity.parse("   \n"), .empty)
        XCTAssertNil(ModelCapacity.ParseResult.empty.value)
    }

    func testParseValidForms() {
        XCTAssertEqual(ModelCapacity.parse("131072"), .valid(131072))
        XCTAssertEqual(ModelCapacity.parse("256K"), .valid(256000))
        XCTAssertEqual(ModelCapacity.parse("256k"), .valid(256000))
        XCTAssertEqual(ModelCapacity.parse("1M"), .valid(1000000))
        XCTAssertEqual(ModelCapacity.parse("1m"), .valid(1000000))
        XCTAssertEqual(ModelCapacity.parse("1.5K"), .valid(1500))
        XCTAssertEqual(ModelCapacity.parse("  256K  "), .valid(256000))
        XCTAssertEqual(ModelCapacity.ParseResult.valid(5).value, 5)
    }

    func testParseInvalidForms() {
        XCTAssertEqual(ModelCapacity.parse("0"), .invalid)
        XCTAssertEqual(ModelCapacity.parse("-1"), .invalid)
        XCTAssertEqual(ModelCapacity.parse("abc"), .invalid)
        XCTAssertEqual(ModelCapacity.parse("1e3"), .invalid)
        // 小数缩放后不是整数。
        XCTAssertEqual(ModelCapacity.parse("1.5"), .invalid)
        // 缩放后不足 1。
        XCTAssertEqual(ModelCapacity.parse("0.0000001K"), .invalid)
        // 超出 Int64 范围。
        XCTAssertEqual(ModelCapacity.parse("9999999999999999999999M"), .invalid)
        XCTAssertNil(ModelCapacity.ParseResult.invalid.value)
    }

    // MARK: - ModelCapacity.positiveInt

    func testPositiveIntFromJSONValues() {
        XCTAssertEqual(ModelCapacity.positiveInt(from: NSNumber(value: 5)), 5)
        XCTAssertNil(ModelCapacity.positiveInt(from: NSNumber(value: 0)))
        XCTAssertNil(ModelCapacity.positiveInt(from: NSNumber(value: -3)))
        XCTAssertNil(ModelCapacity.positiveInt(from: NSNumber(value: 2.5)))
        XCTAssertEqual(ModelCapacity.positiveInt(from: "256K"), 256000)
        XCTAssertNil(ModelCapacity.positiveInt(from: "abc"))
        XCTAssertNil(ModelCapacity.positiveInt(from: NSNull()))
        XCTAssertNil(ModelCapacity.positiveInt(from: nil))
        // Bool 桥接为 NSNumber（doubleValue 1），按正整数 1 处理。
        XCTAssertEqual(ModelCapacity.positiveInt(from: true), 1)
    }

    // MARK: - ProviderModelSchema

    func testOrderedEffortKeysCanonicalFirstUnknownAlphabetical() {
        XCTAssertEqual(ProviderModelSchema.orderedEffortKeys(["high", "off", "zzz", "low", "aaa", "off"]),
                       ["off", "low", "high", "aaa", "zzz"])
        XCTAssertEqual(ProviderModelSchema.orderedEffortKeys([]), [])
    }

    func testReasoningLevelsFallsBackWhenSchemaUnavailable() {
        XCTAssertEqual(ProviderModelSchema.reasoningLevels(from: nil),
                       ProviderModelSchema.canonicalEffortOrder)
        XCTAssertEqual(ProviderModelSchema.reasoningLevels(from: "x"),
                       ProviderModelSchema.fallbackReasoningLevels)
        XCTAssertEqual(ProviderModelSchema.reasoningLevels(from: [:]),
                       ProviderModelSchema.fallbackReasoningLevels)
        XCTAssertEqual(ProviderModelSchema.reasoningLevels(from: ["providers": [:]]),
                       ProviderModelSchema.fallbackReasoningLevels)
    }

    // MARK: - protocolReasoning

    func testProtocolReasoningNonGeminiUnchanged() {
        let levels = ["off", "low", "max"]
        let result = ModelProviderSupport.protocolReasoning(api: "openai", levels: levels)
        XCTAssertEqual(result.levels, levels)
        XCTAssertFalse(result.only)

        let nilAPI = ModelProviderSupport.protocolReasoning(api: nil, levels: levels)
        XCTAssertEqual(nilAPI.levels, levels)
        XCTAssertFalse(nilAPI.only)
    }

    func testProtocolReasoningGeminiNarrows() {
        let result = ModelProviderSupport.protocolReasoning(api: " google-generative-ai ",
                                                            levels: ["off", "low", "max"])
        XCTAssertEqual(result.levels, ["low"])
        XCTAssertTrue(result.only)

        // 收窄后为空 → 回退完整 Gemini 档位。
        let empty = ModelProviderSupport.protocolReasoning(api: ModelProviderSupport.geminiProtocol,
                                                           levels: ["off", "max"])
        XCTAssertEqual(empty.levels, ModelProviderSupport.geminiLevels)
        XCTAssertTrue(empty.only)

        // filter 保持输入顺序。
        let ordered = ModelProviderSupport.protocolReasoning(api: ModelProviderSupport.geminiProtocol,
                                                             levels: ["high", "minimal", "low"])
        XCTAssertEqual(ordered.levels, ["high", "minimal", "low"])
    }

    // MARK: - reasoningError

    func testReasoningErrorDisabledSkipsValidation() {
        XCTAssertNil(ModelProviderSupport.reasoningError(api: "openai", efforts: [], enabled: false))
        XCTAssertNil(ModelProviderSupport.reasoningError(api: "openai",
                                                         efforts: [ReasoningEffortDraft(level: "")],
                                                         enabled: false))
    }

    func testReasoningErrorRequiresNonOffLevel() {
        XCTAssertEqual(ModelProviderSupport.reasoningError(api: "openai", efforts: [], enabled: true),
                       ModelProviderSupport.noNonOffLevelNotice)
        XCTAssertEqual(ModelProviderSupport.reasoningError(api: "openai",
                                                           efforts: [ReasoningEffortDraft(level: "off")],
                                                           enabled: true),
                       ModelProviderSupport.noNonOffLevelNotice)
    }

    func testReasoningErrorEmptyAndDuplicateLevels() {
        XCTAssertEqual(ModelProviderSupport.reasoningError(api: "openai",
                                                           efforts: [ReasoningEffortDraft(level: "  ")],
                                                           enabled: true),
                       ModelProviderSupport.emptyLevelNotice)
        XCTAssertEqual(ModelProviderSupport.reasoningError(api: "openai",
                                                           efforts: [ReasoningEffortDraft(level: "low", apiValue: "x"),
                                                                     ReasoningEffortDraft(level: "low", apiValue: "y")],
                                                           enabled: true),
                       ModelProviderSupport.duplicateLevelNotice)
    }

    func testReasoningErrorMissingWireValue() {
        XCTAssertEqual(ModelProviderSupport.reasoningError(api: "openai",
                                                           efforts: [ReasoningEffortDraft(level: "low")],
                                                           enabled: true),
                       ModelProviderSupport.missingWireNotice)
        XCTAssertEqual(ModelProviderSupport.reasoningError(api: "openai",
                                                           efforts: [ReasoningEffortDraft(level: "low", apiValue: "   ")],
                                                           enabled: true),
                       ModelProviderSupport.missingWireNotice)
    }

    func testReasoningErrorValidDrafts() {
        XCTAssertNil(ModelProviderSupport.reasoningError(api: "openai",
                                                         efforts: [ReasoningEffortDraft(level: "off"),
                                                                   ReasoningEffortDraft(level: "low", apiValue: "low")],
                                                         enabled: true))
        // 档位名两侧空白被 trim。
        XCTAssertNil(ModelProviderSupport.reasoningError(api: "openai",
                                                         efforts: [ReasoningEffortDraft(level: " low ", apiValue: "low")],
                                                         enabled: true))
    }

    func testReasoningErrorGeminiProtocol() {
        let gemini = ModelProviderSupport.geminiProtocol
        XCTAssertEqual(ModelProviderSupport.reasoningError(api: gemini,
                                                           efforts: [ReasoningEffortDraft(level: "off")],
                                                           enabled: true),
                       ModelProviderSupport.levelsOnlyNotice)
        XCTAssertEqual(ModelProviderSupport.reasoningError(api: gemini,
                                                           efforts: [ReasoningEffortDraft(level: "low", apiValue: "high")],
                                                           enabled: true),
                       ModelProviderSupport.levelsOnlyNotice)
        XCTAssertNil(ModelProviderSupport.reasoningError(api: gemini,
                                                         efforts: [ReasoningEffortDraft(level: "low", apiValue: "low"),
                                                                   ReasoningEffortDraft(level: "high", apiValue: "high")],
                                                         enabled: true))
        // api 两侧空白被 trim 后仍按 Gemini 校验。
        XCTAssertEqual(ModelProviderSupport.reasoningError(api: "  \(gemini)  ",
                                                           efforts: [ReasoningEffortDraft(level: "max", apiValue: "max")],
                                                           enabled: true),
                       ModelProviderSupport.levelsOnlyNotice)
    }
}