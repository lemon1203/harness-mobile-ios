import SwiftUI
import UIKit
import PhotosUI
import Combine

private struct QuestionDraft {
    var selected: [String] = []
    var custom: String = ""
    var skipped: Bool = false
}

internal struct QuestionSheet: View {
    let request: PendingQuestionRequest
    let isBusy: Bool
    let errorText: String?
    let onSubmit: ([UserQuestionAnswerItem]) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drafts: [String: QuestionDraft] = [:]

    private var sheetTitle: String {
        switch request.questions.first?.intentKind {
        case "plan-review": return "计划待审"
        case "approval": return "需要授权"
        default: return "等待你的回答"
        }
    }

    private var subtitle: String {
        switch request.questions.first?.intentKind {
        case "plan-review": return "模型提交了执行计划，请审阅后选择或补充说明。"
        case "approval": return "模型需要你的确认才能继续，请选择官方选项。"
        default: return "模型正在等待你的回答，选择选项或直接输入。"
        }
    }

    /// CUA 授权卡：宿主约定自由文本永不授权且 custom 非空等同拒绝，只渲染官方选项。
    private func allowsCustom(_ question: UserQuestionItem) -> Bool {
        question.intentKind != "approval"
    }

    private var canSubmit: Bool {
        !isBusy && !request.questions.isEmpty && request.questions.allSatisfy { isAnswered($0) }
    }

    private func draft(for question: UserQuestionItem) -> QuestionDraft {
        drafts[question.id] ?? QuestionDraft()
    }

    private func setDraft(_ value: QuestionDraft, for question: UserQuestionItem) {
        drafts[question.id] = value
    }

    private func trimmedCustom(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func isAnswered(_ question: UserQuestionItem) -> Bool {
        let draft = draft(for: question)
        return draft.skipped || !draft.selected.isEmpty
            || (allowsCustom(question) && !trimmedCustom(draft.custom).isEmpty)
    }

    private func pick(_ option: UserQuestionOption, in question: UserQuestionItem) {
        var next = draft(for: question)
        next.skipped = false
        if question.multiSelect {
            if next.selected.contains(option.label) {
                next.selected.removeAll { $0 == option.label }
            } else {
                next.selected.append(option.label)
            }
        } else {
            next.selected = [option.label]
            next.custom = ""
        }
        setDraft(next, for: question)
    }

    private func customBinding(_ question: UserQuestionItem) -> Binding<String> {
        Binding(
            get: { self.draft(for: question).custom },
            set: { text in
                guard self.allowsCustom(question) else { return }
                var next = self.draft(for: question)
                next.custom = text
                next.skipped = false
                if !question.multiSelect && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    next.selected = []
                }
                self.drafts[question.id] = next
            }
        )
    }

    private func toggleSkip(_ question: UserQuestionItem) {
        var next = draft(for: question)
        next.skipped.toggle()
        if next.skipped {
            next.selected = []
            next.custom = ""
        }
        setDraft(next, for: question)
    }

    private func submit() {
        guard canSubmit else { return }
        HMHaptics.press()
        onSubmit(assembleAnswers())
    }

    private func skipAll() {
        guard !isBusy, !request.questions.isEmpty else { return }
        HMHaptics.tap()
        onSubmit(request.questions.map { UserQuestionAnswerItem(id: $0.id, selected: []) })
    }

    /// 官方口径：跳过 → selected:[]；单选自定义 → selected:[] + custom；
    /// 多选保留 selected + custom；空 custom 不传；推荐后缀在提交时尽量剥离。
    private func assembleAnswers() -> [UserQuestionAnswerItem] {
        request.questions.map { question in
            let current = draft(for: question)
            if current.skipped {
                return UserQuestionAnswerItem(id: question.id, selected: [])
            }
            let custom = allowsCustom(question) ? trimmedCustom(current.custom) : ""
            let selected = current.selected.map { Self.cleanedOptionLabel($0, options: question.options) }
            if !question.multiSelect {
                if !custom.isEmpty {
                    return UserQuestionAnswerItem(id: question.id, selected: [], custom: custom)
                }
                return UserQuestionAnswerItem(id: question.id, selected: selected)
            }
            return UserQuestionAnswerItem(id: question.id, selected: selected, custom: custom.isEmpty ? nil : custom)
        }
    }

    private static func recommendedSuffixLength(_ label: String) -> Int? {
        let lower = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for suffix in ["(推荐)", "（推荐）", "(recommended)", "（recommended）"] {
            if lower.hasSuffix(suffix) { return suffix.count }
        }
        return nil
    }

    private static func displayOptionLabel(_ label: String) -> String {
        guard let length = recommendedSuffixLength(label) else { return label }
        return String(label.trimmingCharacters(in: .whitespacesAndNewlines).dropLast(length))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 仅当剥离后的文案不与同题其它选项原名冲突时才去后缀（如 ["A", "A (推荐)"] 保留原 label）。
    private static func cleanedOptionLabel(_ label: String, options: [UserQuestionOption]) -> String {
        let stripped = displayOptionLabel(label)
        guard stripped != label else { return label }
        if options.contains(where: { $0.label == stripped }) { return label }
        return stripped
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(HMColor.textSecondary)
                        if request.questions.count > 1 {
                            Text("共 \(request.questions.count) 个问题")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(HMColor.textTertiary)
                        }
                    }

                    ForEach(Array(request.questions.enumerated()), id: \.offset) { index, question in
                        questionCard(question, index: index)
                    }

                    if let errorText, !errorText.isEmpty {
                        errorRow(errorText)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 20)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 10) {
                    Button {
                        submit()
                    } label: {
                        HStack(spacing: 8) {
                            if isBusy {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "paperplane.fill")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            Text(isBusy ? "正在提交…" : "提交回答")
                        }
                    }
                    .buttonStyle(HMButtonStyle(kind: .primary, height: 50))
                    .disabled(!canSubmit)

                    Button {
                        skipAll()
                    } label: {
                        Text("跳过全部")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                }
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 12)
                .background(HMColor.canvas)
            }
            .navigationTitle(sheetTitle)
            .navigationBarTitleDisplayMode(.inline)
        }
        .hmSolidSheet()
        .presentationDetents([.large])
        .presentationContentInteraction(.scrolls)
        .presentationDragIndicator(.hidden)
        .onChange(of: request.rpcId) { _, _ in drafts.removeAll() }
    }

    @ViewBuilder
    private func questionCard(_ question: UserQuestionItem, index: Int) -> some View {
        let current = draft(for: question)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                if request.questions.count > 1 {
                    Text("\(index + 1)/\(request.questions.count)")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(HMColor.textTertiary)
                }
                if let header = question.header, !header.isEmpty {
                    Text(header)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(HMColor.textSecondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                        toggleSkip(question)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: current.skipped ? "forward.end.fill" : "forward.end")
                            .font(.system(size: 11, weight: .semibold))
                        Text(current.skipped ? "已跳过" : "跳过")
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(current.skipped ? HMColor.warning : HMColor.textSecondary)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .background(HMColor.fillSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .accessibilityLabel(current.skipped ? "取消跳过第\(index + 1)题" : "跳过第\(index + 1)题")
            }

            let localizedPrompt = question.displayQuestion?.trimmingCharacters(in: .whitespacesAndNewlines)
            let prompt = (localizedPrompt?.isEmpty == false ? localizedPrompt : nil) ?? question.question
            Text(prompt)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(HMColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            if let detail = (question.displayDetail ?? question.detail), !detail.isEmpty {
                detailView(detail, format: question.detailFormat)
            }

            let links = question.links.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if !links.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(links.enumerated()), id: \.offset) { _, link in
                        if let url = URL(string: link),
                           let scheme = url.scheme?.lowercased(),
                           scheme == "http" || scheme == "https" {
                            Link(destination: url) {
                                Text(link)
                                    .font(.system(size: 12))
                                    .foregroundStyle(HMColor.accent)
                                    .underline()
                                    .textSelection(.enabled)
                            }
                        } else {
                            Text(link)
                                .font(.system(size: 12))
                                .foregroundStyle(HMColor.textSecondary)
                                .textSelection(.enabled)
                        }
                    }
                }
            }

            if !question.options.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(question.options.enumerated()), id: \.offset) { optionIndex, option in
                        if optionIndex > 0 { HMDivider(leadingInset: 34) }
                        optionRow(option, in: question)
                    }
                }
                .background(HMColor.canvas, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }

            if !current.skipped && allowsCustom(question) {
                let placeholder = question.options.isEmpty
                    ? "输入你的答案"
                    : (question.multiSelect ? "补充你的答案" : "用自己的话回答")
                TextField(placeholder, text: customBinding(question), axis: .vertical)
                    .font(.system(size: 14))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(1...5)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .padding(.vertical, 8)
                    .background(HMColor.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .disabled(isBusy)
                    .accessibilityLabel("第\(index + 1)题自定义回答")
            }
        }
        .padding(14)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }

    private func optionRow(_ option: UserQuestionOption, in question: UserQuestionItem) -> some View {
        return Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                pick(option, in: question)
            }
        } label: {
            let selected = draft(for: question).selected.contains(option.label)
            let recommended = Self.recommendedSuffixLength(option.label) != nil
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: selected
                    ? (question.multiSelect ? "checkmark.square.fill" : "checkmark.circle.fill")
                    : (question.multiSelect ? "square" : "circle"))
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(selected ? HMColor.ink : HMColor.textTertiary)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .frame(width: 22)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(Self.displayOptionLabel(option.label))
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(HMColor.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        if recommended {
                            Text("推荐")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(HMColor.textSecondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(HMColor.control, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                        Spacer(minLength: 0)
                    }
                    if let description = option.description, !description.isEmpty {
                        Text(description)
                            .font(.system(size: 12))
                            .foregroundStyle(HMColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .background(selected ? HMColor.accentSurface.opacity(0.7) : Color.clear)
        }
        .buttonStyle(.plain)
        .disabled(isBusy || draft(for: question).skipped)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(draft(for: question).selected.contains(option.label) ? .isSelected : [])
    }

    @ViewBuilder
    private func detailView(_ text: String, format: String?) -> some View {
        if format == "code" || format == "diff" {
            ScrollView([.horizontal, .vertical]) {
                Text(text)
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .foregroundStyle(HMColor.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 220, alignment: .topLeading)
            .padding(11)
            .background(HMColor.codeSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            ScrollView {
                HMMarkdownText(text: text, isStreaming: false)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 280)
            .padding(11)
            .background(HMColor.canvas, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    @ViewBuilder
    private func errorRow(_ message: String) -> some View {
        Label {
            Text(message)
                .font(.footnote)
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(3)
                .textSelection(.enabled)
        } icon: {
            Image(systemName: "exclamationmark.circle")
                .font(.footnote)
        }
        .foregroundStyle(HMColor.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
