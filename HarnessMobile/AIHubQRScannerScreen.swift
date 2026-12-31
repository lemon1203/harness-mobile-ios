import SwiftUI
import UIKit

/// 全屏扫码界面：只负责相机预览、权限/不可用提示与关闭；识别到 dshpair:// 后回传并关闭。
internal struct AIHubQRScannerScreen: View {
    let onCode: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var cameraMessage: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            AIHubQRScannerView(onCode: { code in
                dismiss()
                onCode(code)
            }, onError: { message in
                cameraMessage = message
            })
            .ignoresSafeArea()

            VStack(spacing: 0) {
                ZStack {
                    Text("扫码配对")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .lineLimit(1)
                    HStack {
                        Spacer(minLength: 0)
                        HMGlassChromeButton(systemName: "xmark", label: "关闭扫码", size: 44) {
                            HMHaptics.tap()
                            dismiss()
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16)
                .padding(.top, 8)

                Spacer(minLength: 0)

                if let cameraMessage {
                    VStack(spacing: 12) {
                        HMSettingsIconTile(
                            symbol: "camera.fill",
                            color: HMIconPalette.orange,
                            size: 48,
                            iconSize: 22,
                            cornerRadius: 13
                        )
                        Text("无法扫码")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                        Text(cameraMessage)
                            .font(.system(size: 13.5, weight: .regular))
                            .foregroundStyle(HMColor.textSecondary)
                            .multilineTextAlignment(.center)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("关闭") {
                            HMHaptics.tap()
                            dismiss()
                        }
                        .buttonStyle(HMButtonStyle(kind: .primary, height: 46, fullWidth: true))
                        .padding(.top, 4)
                    }
                    .padding(22)
                    .frame(maxWidth: 320)
                    .background(HMColor.surface, in: RoundedRectangle(cornerRadius: HMMetrics.radiusL, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: HMMetrics.radiusL, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    .padding(.bottom, 36)
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.system(size: 14, weight: .semibold))
                        Text("对准电脑面板上的 AI Hub 配对二维码")
                            .font(.system(size: 13.5, weight: .medium))
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background(Color.black.opacity(0.62), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8))
                    .padding(.horizontal, 24)
                    .padding(.bottom, 36)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
