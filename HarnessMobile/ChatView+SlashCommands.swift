import SwiftUI
import UIKit
import PhotosUI
import Combine

extension ChatView {

    // MARK: - 斜杠命令面板 / 命令结果反馈

    /// 仅当输入以 `/` 开头且还在输入命令名（尚未输入空格/参数）时返回查询串。
    internal var visibleSlashQuery: String? {
        guard !store.isSending, !isRunningCommand, store.isReady, !showModelPanel,
              !externalPanelPresented, !store.slashCommands.isEmpty else { return nil }
        let draft = self.draft
        guard draft.hasPrefix("/") else { return nil }
        let remainder = draft.dropFirst()
        if remainder.contains(where: { $0 == " " || $0 == "\n" || $0 == "\t" }) { return nil }
        return String(remainder).lowercased()
    }

    internal func filteredSlashCommands(for query: String) -> [SlashCommandOption] {
        let commands = store.slashCommands
        guard !query.isEmpty else { return commands }
        let prefixMatches = commands.filter { $0.name.lowercased().hasPrefix(query) }
        if !prefixMatches.isEmpty { return prefixMatches }
        return commands.filter {
            $0.name.lowercased().contains(query) || $0.description.lowercased().contains(query)
        }
    }

    internal func selectSlashCommand(_ command: SlashCommandOption) {
        HMHaptics.select()
        store.setDraftText("/\(command.name) ", for: draftKey)
    }

    internal func insertSlashCommand(_ command: SlashCommandOption) {
        // 附件面板已触发选择反馈，输入框聚焦等面板真正关闭后再做。
        store.setDraftText("/\(command.name) ", for: draftKey)
    }

    /// 输入框里的 `/name ...` 是否对应官方 `commands/list` 返回的命令；未知 `/xxx` 仍按普通文本发送给模型。
    internal func matchedSlashCommand(in trimmed: String) -> SlashCommandOption? {
        guard trimmed.hasPrefix("/") else { return nil }
        let body = trimmed.dropFirst()
        let name = body.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
            .first?.lowercased() ?? ""
        guard !name.isEmpty else { return nil }
        return store.slashCommands.first(where: { $0.name.lowercased() == name })
    }

    internal func presentCommandResult(_ result: SlashCommandResult, commandName: String) {
        switch result.kind {
        case .success:
            let text = (result.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            HMHaptics.success()
            showCommandNotice(text.isEmpty ? "已执行 /\(commandName)" : text, isError: false, autoDismiss: true)
        case .error:
            let text = (result.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            HMHaptics.error()
            showCommandNotice(text.isEmpty ? "命令 /\(commandName) 执行失败" : text, isError: true, autoDismiss: false)
        case .unknown:
            HMHaptics.warning()
            showCommandNotice("未识别的命令：/\(commandName)。请检查命令名或参数，或重新输入 / 查看可用命令。", isError: true, autoDismiss: false)
        }
    }

    internal func showCommandNotice(_ text: String, isError: Bool, autoDismiss: Bool) {
        commandNoticeToken &+= 1
        let token = commandNoticeToken
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            commandNotice = HMChatCommandNotice(text: text, isError: isError)
        }
        if autoDismiss {
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                guard commandNoticeToken == token else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { commandNotice = nil }
            }
        }
    }

    @ViewBuilder
    internal func commandNoticeCard(_ notice: HMChatCommandNotice) -> some View {
        let tint = notice.isError ? HMColor.warning : HMColor.accent
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "terminal.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text(notice.text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(HMColor.textPrimary)
                .lineSpacing(2)
                .lineLimit(5)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                HMHaptics.tap()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { commandNotice = nil }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(HMColor.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(HMColor.fillSoft, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("关闭命令结果")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(tint.opacity(0.25), lineWidth: 0.9)
        )
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }


}
