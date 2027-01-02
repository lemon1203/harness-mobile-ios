import Foundation
import UIKit

// HMNativeFullTextViewController.swift — 原生全屏/半屏只读文本查看器（纯 UIKit，用于工具完整输出等长文本 sheet）。
// 由宿主 VC 以 UINavigationController 包装并以 sheet detents（.medium / .large）呈现；不在时间线行内。

/// 点过正文后，系统的 ⌘C 可能直接派发给 UITextView，而不是控制器的快捷键。
private final class HMNativeFullTextView: UITextView {
    var onCopyFullText: (() -> Bool)?

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(copy(_:)), onCopyFullText != nil { return true }
        return super.canPerformAction(action, withSender: sender)
    }

    override func copy(_ sender: Any?) {
        let selection = selectedRange
        if selection.length == 0 || selection.location == NSNotFound {
            _ = onCopyFullText?()
        } else if isFirstResponder {
            super.copy(sender)
        } else {
            // 控制器仍持有焦点时，直接按 UITextView 的 UTF-16 选区取已加载文本。
            UIPasteboard.general.string = textStorage.attributedSubstring(from: selection).string
        }
    }
}

final class HMNativeFullTextViewController: UIViewController {
    private let headerTitle: String
    private let contentText: String
    // iOS 16+ 默认使用 TextKit 2；不访问兼容模式的 layoutManager，也不请求全文尺寸。
    private let textView = HMNativeFullTextView(frame: .zero, textContainer: nil)
    private var nextIndex: String.Index
    private var appendTask: Task<Void, Never>?

    init(title: String, text: String) {
        self.headerTitle = title
        self.contentText = text
        self.nextIndex = text.startIndex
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
        textView.accessibilityLabel = headerTitle
        if !contentText.isEmpty {
            let copyAll = { [weak self] in self?.copyFullText() ?? false }
            textView.onCopyFullText = copyAll
            textView.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: "复制全文") { _ in copyAll() }
            ]
        }
        view.addSubview(textView)
        // 先显示首段。小输出一次赋值；长日志的其余部分不挤占 sheet 的呈现动画。
        if contentText.utf8.count <= 64 * 1024 {
            textView.text = contentText
            nextIndex = contentText.endIndex
        } else {
            appendChunk()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !textView.isFirstResponder { becomeFirstResponder() }
        guard nextIndex < contentText.endIndex, appendTask == nil else { return }
        appendTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, self?.appendChunk() == true {
                // 每批让出主线程给滚动、选择和关闭；不跨挂起点强持有控制器。
                try? await Task.sleep(nanoseconds: 8_000_000)
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        appendTask?.cancel()
        appendTask = nil
    }

    @discardableResult
    private func appendChunk() -> Bool {
        guard nextIndex < contentText.endIndex else { return false }
        // 用 Character 边界顺序前进（不拆 CRLF、代理对、组合字），不重复构造已显示前缀。
        let end = contentText.index(nextIndex, offsetBy: 16_384, limitedBy: contentText.endIndex)
            ?? contentText.endIndex
        let chunk = NSAttributedString(string: String(contentText[nextIndex..<end]), attributes: [
            .font: UIFont.monospacedSystemFont(ofSize: 13, weight: .regular),
            .foregroundColor: HMNativePalette.textPrimary
        ])
        let selection = textView.selectedRange
        textView.textStorage.append(chunk)
        if selection.location != NSNotFound, selection != textView.selectedRange {
            textView.selectedRange = selection
        }
        nextIndex = end
        return end < contentText.endIndex
    }

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        guard !contentText.isEmpty else { return super.keyCommands }
        let copy = UIKeyCommand(input: "c", modifierFlags: .command, action: #selector(copyTapped))
        copy.discoverabilityTitle = textView.selectedRange.length == 0 ? "复制全文" : "复制"
        copy.wantsPriorityOverSystemBehavior = true
        return (super.keyCommands ?? []) + [copy]
    }

    @objc private func copyTapped() {
        textView.copy(nil)
    }

    private func copyFullText() -> Bool {
        guard !contentText.isEmpty else { return false }
        // 即便正文尚在追加也复制原文；避免读取 textView.text 再拼一次全文。
        HMNativeSectionViewFactory.copyCode(contentText)
        UIAccessibility.post(notification: .announcement, argument: "已复制")
        return true
    }

    override func accessibilityPerformEscape() -> Bool {
        closeTapped()
        return true
    }

    @objc private func closeTapped() {
        guard !isBeingDismissed, navigationController?.isBeingDismissed != true else { return }
        if let navigationController, navigationController.viewControllers.first !== self {
            navigationController.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }
}
