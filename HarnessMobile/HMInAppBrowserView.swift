import SwiftUI
import SafariServices

// HMInAppBrowserView.swift — 应用内网页浏览（原生 SFSafariViewController sheet）与对话链接打开路由（官方 linkOpening）

/// 对话链接点击后的去向（纯逻辑）：HTTP(S) 按设置分流，其余交回系统默认处理。
enum HMLinkOpenRoute: Equatable {
    case inAppSidebar(URL)
    case defaultBrowser(URL)
    case system
    case reject
}

/// 官方 Chat `linkOpening` 的移动端路由：只接管 host 非空的 http/https；非法网页链接丢弃，其他 scheme 沿用系统默认。
enum HMLinkOpenPolicy {
    static func route(for url: URL, mode: LinkOpenMode) -> HMLinkOpenRoute {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return .system }
        guard let host = url.host, !host.isEmpty else { return .reject }
        switch mode {
        case .inAppSidebar: return .inAppSidebar(url)
        case .defaultBrowser: return .defaultBrowser(url)
        }
    }
}

/// 应用内 Safari sheet 的呈现项：每次点击生成新 id，同一链接关闭后再点仍会重新呈现。
struct HMLinkBrowserItem: Identifiable, Equatable {
    let id = UUID()
    let url: URL
}

/// 应用内网页浏览：原生 `SFSafariViewController`（内置 Done / 前进后退 / 分享 / 在 Safari 打开）。
/// 由 `HMMarkdownText` 以 `.sheet(item:)` 原生 sheet 呈现；点 Done 通过 delegate 清空呈现项关闭并恢复对话页。
struct HMInAppBrowserView: UIViewControllerRepresentable {
    let url: URL
    let onFinish: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let configuration = SFSafariViewController.Configuration()
        configuration.entersReaderIfAvailable = false
        configuration.barCollapsingEnabled = true
        let controller = SFSafariViewController(url: url, configuration: configuration)
        controller.dismissButtonStyle = .done
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}

    /// 子控制器内嵌在 SwiftUI sheet 里，Done 不一定会自己关掉 sheet：回调清空呈现项让 SwiftUI 关闭。
    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        private let onFinish: () -> Void

        init(onFinish: @escaping () -> Void) {
            self.onFinish = onFinish
            super.init()
        }

        func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
            onFinish()
        }
    }
}
