import SwiftUI

/// 子 Sheet 已被判定关闭、关闭动画进行中（由呈现方在 binding 变 false 时写入 true）。
///
/// 内容侧据此冻结「内容高度 → detent」回写、暂停持续装饰时钟：关闭动画期间不再改 detent，
/// 避免内部状态/异步结果刚好在关闭瞬间改变内容高度，导致 detent 重建与下滑动画抢主线程或回弹。
private struct HMSheetDismissingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// 当前所在 Sheet 是否已进入关闭动画。默认 false（未呈现/正常展示）。
    var hmSheetDismissing: Bool {
        get { self[HMSheetDismissingKey.self] }
        set { self[HMSheetDismissingKey.self] = newValue }
    }
}
