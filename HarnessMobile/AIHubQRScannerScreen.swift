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
                HStack {
                    Spacer(minLength: 0)
                    Button {
                        HMHaptics.tap()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .frame(width: 44, height: 44)
                            .background(Color.black.opacity(0.46), in: Circle())
                            .contentShape(Circle())
                    }
                    .accessibilityLabel("关闭扫码")
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                Spacer(minLength: 0)

                if let cameraMessage {
                    VStack(spacing: 12) {
                        Image(systemName: "camera.fill")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(HMColor.textSecondary)
                        Text("无法扫码")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                        Text(cameraMessage)
                            .font(.system(size: 13))
                            .foregroundStyle(HMColor.textSecondary)
                            .multilineTextAlignment(.center)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("关闭") {
                            HMHaptics.tap()
                            dismiss()
                        }
                        .buttonStyle(HMButtonStyle(kind: .primary, height: 44, fullWidth: false))
                        .padding(.top, 2)
                    }
                    .padding(22)
                    .frame(maxWidth: 320)
                    .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    .padding(.bottom, 36)
                } else {
                    HStack(spacing: 7) {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.system(size: 13, weight: .semibold))
                        Text("对准电脑面板上的 AI Hub 配对二维码")
                            .font(.system(size: 13.5, weight: .medium))
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.58), in: Capsule())
                    .padding(.bottom, 36)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
