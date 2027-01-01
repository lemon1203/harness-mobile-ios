import Foundation
import UIKit

// HMNativeFullTextViewController.swift — 原生全屏/半屏只读文本查看器（纯 UIKit，用于工具完整输出等长文本 sheet）。
// 由宿主 VC 以 UINavigationController 包装并以 sheet detents（.medium / .large）呈现；不在时间线行内。

final class HMNativeFullTextViewController: UIViewController {
    private let headerTitle: String
    private let contentText: String
    private let textView = UITextView()

    init(title: String, text: String) {
        self.headerTitle = title
        self.contentText = text
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = headerTitle
        view.backgroundColor = .systemBackground

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "关闭", style: .done, target: self, action: #selector(closeTapped))
        navigationItem.rightBarButtonItem?.accessibilityLabel = "关闭"

        textView.translatesAutoresizingMaskIntoConstraints = true
        textView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        textView.frame = view.bounds
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = true
        textView.alwaysBounceVertical = true
        textView.showsVerticalScrollIndicator = true
        textView.showsHorizontalScrollIndicator = false
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 24, right: 16)
        textView.backgroundColor = .clear
        textView.font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.textColor = HMNativePalette.textPrimary
        textView.text = contentText
        textView.accessibilityLabel = headerTitle
        view.addSubview(textView)
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }
}
