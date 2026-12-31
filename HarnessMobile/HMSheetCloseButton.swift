import SwiftUI

/// Sheet 顶栏统一关闭按钮：18pt semibold `xmark`，44×44 圆形热区（`HMSettingsBackButton` 同款几何）。
/// 宿主位于系统 `.toolbar`（系统已提供玻璃 chrome），不叠加 glassEffect；内含统一轻点触感。
struct HMSheetCloseButton: View {
    let accessibilityLabel: String
    let action: () -> Void

    var body: some View {
        Button {
            HMHaptics.tap()
            action()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(HMColor.accent)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .contentShape(Circle())
        .fixedSize()
        .accessibilityLabel(accessibilityLabel)
    }
}
