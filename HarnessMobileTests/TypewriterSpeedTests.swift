// TypewriterSpeedTests：打字机速度档位（build 135：默认 / 四档映射 / 30fps 单帧 ≤1 字约束 / 持久化恢复）。
import Foundation
// check.py 的 import 扫描不识别属性前缀（白名单不含 XCTest，见 docs/xctest-plan.md）。
@preconcurrency import XCTest

/// TypewriterSpeed（Foundation-only，源码直接编入测试 target；AppSettings 胶水层由 stream_reveal_replay 的源码不变量核对）。
/// 覆盖：默认标准档（= build 134 旧 baseRate 18）、四档顺序与显示名、速率映射（慢 12 / 标准 18 / 快 26 / 直接显示无速率）、
/// 档位单调 + 每档满足 30fps 单帧 ≤1 字、UserDefaults key 往返与缺失 / 非法值回退。
final class TypewriterSpeedTests: XCTestCase {
    private let suiteName = "com.lemon1203.harnessmobile.tests.TypewriterSpeedTests"
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    // MARK: - 默认 / 顺序 / 显示名

    func testDefaultsToStandardAndExposesPickerOrder() {
        XCTAssertEqual(TypewriterSpeed.defaultSpeed, .standard, "build 135 默认标准档（保持 build 134 行为）")
        XCTAssertEqual(TypewriterSpeed.allCases, [.slow, .standard, .fast, .instant], "设置分段控件顺序：慢/标准/快/直接显示")
        XCTAssertEqual(TypewriterSpeed.allCases.map(\.title), ["慢", "标准", "快", "直接显示"])
        XCTAssertEqual(TypewriterSpeed.allCases.map(\.id), ["slow", "standard", "fast", "instant"])
        XCTAssertEqual(TypewriterSpeed.allCases.map(\.rawValue), ["slow", "standard", "fast", "instant"])
        XCTAssertTrue(TypewriterSpeed.allCases.allSatisfy { !$0.detail.isEmpty }, "每档都有说明副文")
        XCTAssertEqual(TypewriterSpeed.instant.title, "直接显示")
        XCTAssertTrue(TypewriterSpeed.instant.isInstant)
        XCTAssertFalse(TypewriterSpeed.slow.isInstant)
        XCTAssertFalse(TypewriterSpeed.standard.isInstant)
        XCTAssertFalse(TypewriterSpeed.fast.isInstant)
    }

    // MARK: - 速率映射（慢 12 / 标准 18 / 快 26 / 直接显示 = 不逐字）

    func testRateMappingMatchesBuild135Tiers() {
        XCTAssertEqual(TypewriterSpeed.slow.revealRate, 12, accuracy: 0.0001)
        XCTAssertEqual(TypewriterSpeed.standard.revealRate, 18, accuracy: 0.0001)
        XCTAssertEqual(TypewriterSpeed.fast.revealRate, 26, accuracy: 0.0001)
        XCTAssertEqual(TypewriterSpeed.slow.rate ?? -1, 12, accuracy: 0.0001)
        XCTAssertEqual(TypewriterSpeed.standard.rate ?? -1, 18, accuracy: 0.0001)
        XCTAssertEqual(TypewriterSpeed.fast.rate ?? -1, 26, accuracy: 0.0001)
        // 直接显示：不走逐字 → 无速率；revealRate 仅作参数占位回退标准速率（该档由 isInstant 强制 snap）。
        XCTAssertNil(TypewriterSpeed.instant.rate, "直接显示档不走逐字，rate 必须为 nil")
        XCTAssertEqual(TypewriterSpeed.instant.revealRate, TypewriterSpeed.standardRate, accuracy: 0.0001)
        // 标准档与旧常量同值（旧 baseRate 18 行为不变；HMStreamRevealPolicy 默认参数即它）。
        XCTAssertEqual(TypewriterSpeed.standardRate, HMStreamRevealPolicy.baseRate, accuracy: 0.0001)
        XCTAssertEqual(TypewriterSpeed.standard.revealRate, HMStreamRevealPolicy.baseRate, accuracy: 0.0001)
        XCTAssertEqual(TypewriterSpeed.slowRate, 12, accuracy: 0.0001)
        XCTAssertEqual(TypewriterSpeed.fastRate, 26, accuracy: 0.0001)
    }

    // MARK: - 档位单调 + 每档 30fps 单帧 ≤1 字

    func testRatesAreMonotonicAndSatisfy30fpsOneCharPerFrame() {
        let rates = TypewriterSpeed.allCases.compactMap(\.rate)
        XCTAssertEqual(rates, [12, 18, 26], "三档逐字速率必须单调递增：慢 12 < 标准 18 < 快 26")
        XCTAssertEqual(rates, rates.sorted())
        XCTAssertLessThan(TypewriterSpeed.slow.revealRate, TypewriterSpeed.standard.revealRate)
        XCTAssertLessThan(TypewriterSpeed.standard.revealRate, TypewriterSpeed.fast.revealRate)
        for speed in TypewriterSpeed.allCases where !speed.isInstant {
            let rate = speed.revealRate
            XCTAssertGreaterThan(rate, 0)
            XCTAssertLessThanOrEqual(rate, HMStreamRevealPolicy.rateCeiling, "\(speed.title) 档速率必须 ≤30 字/秒")
            XCTAssertLessThanOrEqual(rate / 30.0, 1.0, "\(speed.title) 档 30fps 单帧平均必须 ≤1 字")
            XCTAssertEqual(HMStreamRevealPolicy.normalizedRate(rate), rate, accuracy: 0.0001,
                           "\(speed.title) 档速率不得被策略规范化改写")
        }
        XCTAssertEqual(HMStreamRevealPolicy.normalizedRate(0), HMStreamRevealPolicy.baseRate, accuracy: 0.0001)
        XCTAssertEqual(HMStreamRevealPolicy.normalizedRate(-12), HMStreamRevealPolicy.baseRate, accuracy: 0.0001)
        XCTAssertEqual(HMStreamRevealPolicy.normalizedRate(.nan), HMStreamRevealPolicy.baseRate, accuracy: 0.0001)
        XCTAssertEqual(HMStreamRevealPolicy.normalizedRate(99), HMStreamRevealPolicy.rateCeiling, accuracy: 0.0001)
        XCTAssertEqual(HMStreamRevealPolicy().rate, HMStreamRevealPolicy.baseRate, accuracy: 0.0001,
                       "策略默认参数 = 18（旧调用不变）")
    }

    // MARK: - 持久化恢复（与 AppSettings.didSet / init 同一套 key + resolved）

    func testPersistsAndRestoresEveryCaseThroughDefaultsKey() {
        XCTAssertEqual(TypewriterSpeed.defaultsKey, "harness-mobile.settings.typewriter-speed.v1")
        for speed in TypewriterSpeed.allCases {
            // AppSettings.didSet 写 rawValue；AppSettings.init 用 resolved(rawValue:) 读回。
            defaults.set(speed.rawValue, forKey: TypewriterSpeed.defaultsKey)
            XCTAssertEqual(defaults.string(forKey: TypewriterSpeed.defaultsKey), speed.rawValue)
            XCTAssertEqual(TypewriterSpeed.resolved(rawValue: defaults.string(forKey: TypewriterSpeed.defaultsKey)),
                           speed, "\(speed.title) 档写入后必须原样恢复")
        }
        // 旧版本从未写过该 key → 默认标准（保持现行为）。
        let fresh = UserDefaults(suiteName: suiteName)!
        fresh.removePersistentDomain(forName: suiteName)
        XCTAssertNil(fresh.string(forKey: TypewriterSpeed.defaultsKey))
        XCTAssertEqual(TypewriterSpeed.resolved(rawValue: fresh.string(forKey: TypewriterSpeed.defaultsKey)), .standard)
    }

    // MARK: - 非法 / 缺失值回退标准（不崩、不猜、不改写存储）

    func testMissingOrUnknownStoredValueFallsBackToStandard() {
        XCTAssertEqual(TypewriterSpeed.resolved(rawValue: nil), .standard)
        XCTAssertEqual(TypewriterSpeed.resolved(rawValue: ""), .standard)
        XCTAssertEqual(TypewriterSpeed.resolved(rawValue: "turbo"), .standard)
        XCTAssertEqual(TypewriterSpeed.resolved(rawValue: "SLOW"), .standard, "rawValue 大小写敏感，非法值一律回退标准")
        XCTAssertEqual(TypewriterSpeed.resolved(rawValue: "slow"), .slow)
        XCTAssertEqual(TypewriterSpeed.resolved(rawValue: "fast"), .fast)
        XCTAssertEqual(TypewriterSpeed.resolved(rawValue: "instant"), .instant)
        XCTAssertEqual(TypewriterSpeed.resolved(rawValue: "instant").isInstant, true)
        XCTAssertEqual(TypewriterSpeed.resolved(rawValue: "instant").rate, nil)
        // 回退不改写 UserDefaults：非法存储值读回仍保持原样（用户下次选择才覆盖）。
        defaults.set("turbo", forKey: TypewriterSpeed.defaultsKey)
        _ = TypewriterSpeed.resolved(rawValue: defaults.string(forKey: TypewriterSpeed.defaultsKey))
        XCTAssertEqual(defaults.string(forKey: TypewriterSpeed.defaultsKey), "turbo")
    }
}
