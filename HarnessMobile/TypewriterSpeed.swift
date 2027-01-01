import Foundation

// TypewriterSpeed：打字机速度档位（build 135，Foundation-only 纯逻辑，可 unhosted XCTest）。
// 全局设置（本机 / 远程共用；不涉及 DSH 设置）；仅影响流式回复的逐字显示。
// 档位速率约束：每档 30fps 单帧平均 ≤1 字（≤30 字/秒），且揭示策略仍有 maxCharsPerFrame=1 硬封顶；
// 默认标准 = build 134 旧 baseRate 18（行为完全一致）；instant 不走逐字（上层按 snap / 立即全文显示）。

/// 打字机速度档位：慢 / 标准 / 快 / 直接显示。
enum TypewriterSpeed: String, CaseIterable, Identifiable, Hashable {
    case slow
    case standard
    case fast
    case instant

    var id: String { rawValue }

    /// 设置分段控件显示名。
    var title: String {
        switch self {
        case .slow: return "慢"
        case .standard: return "标准"
        case .fast: return "快"
        case .instant: return "直接显示"
        }
    }

    /// 档位说明（设置页副文 / 测试 / 诊断）。
    var detail: String {
        switch self {
        case .slow: return "每秒约 12 字，逐字更慢"
        case .standard: return "每秒约 18 字（默认，与之前行为一致）"
        case .fast: return "每秒约 26 字，更快打完"
        case .instant: return "不逐字，流式回复立即整段显示"
        }
    }

    /// 慢档逐字速率（字符/秒）：12（30fps 下约 0.4 字/帧）。
    static let slowRate: Double = 12
    /// 标准档逐字速率（字符/秒）：18 = build 134 旧 `HMStreamRevealPolicy.baseRate`（默认）。
    static let standardRate: Double = 18
    /// 快档逐字速率（字符/秒）：26（30fps 下约 0.87 字/帧，≤30 保证 30fps 不超 1 字/帧）。
    static let fastRate: Double = 26
    /// 默认档位：标准（保持 build 134 行为）。
    static let defaultSpeed: TypewriterSpeed = .standard
    /// 持久化 key（AppSettings.typewriterSpeedKey 复用同一常量，避免两处字面量分叉）。
    static let defaultsKey = "harness-mobile.settings.typewriter-speed.v1"

    /// 逐字揭示速率（字符/秒）；`instant` 不走逐字 → nil（上层立即对齐全文 / snap）。
    var rate: Double? {
        switch self {
        case .slow: return Self.slowRate
        case .standard: return Self.standardRate
        case .fast: return Self.fastRate
        case .instant: return nil
        }
    }

    /// 是否直接显示（不逐字，等价 reveal 模式 snap；不挂 30fps 时钟）。
    var isInstant: Bool { self == .instant }

    /// 传给揭示策略的速率值：`instant` 回退标准速率仅作参数占位（该档由 `isInstant` 强制 snap，不进逐字路径）。
    var revealRate: Double { rate ?? Self.standardRate }

    /// 从持久化原始字符串恢复：缺失 / 非法值一律回退 `.standard`（保持旧行为，不崩不猜）。
    static func resolved(rawValue: String?) -> TypewriterSpeed {
        guard let rawValue, let speed = TypewriterSpeed(rawValue: rawValue) else { return defaultSpeed }
        return speed
    }
}
