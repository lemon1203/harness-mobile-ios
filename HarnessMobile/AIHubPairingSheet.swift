import SwiftUI
import UIKit

/// 配对流程：扫码或粘贴 dshpair 数据 → 解析确认 → 加密配对 → Keychain 保存 → 更新档案。
struct AIHubPairingSheet: View {
    @ObservedObject var registry: ConnectionRegistry
    var repairProfileID: UUID? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.hmDismissScreenAction) private var dismissScreen

    @State private var inviteText = ""
    @State private var invite: AIHubPairingInvite?
    @State private var selectedCandidateID: String?
    @State private var parseError: String?
    @State private var pairingError: String?
    @State private var isPairing = false
    @State private var pairingTask: Task<Void, Never>?
    @State private var showScanner = false

    private var selectedCandidate: AIHubPairingCandidate? {
        guard let invite, let selectedCandidateID else { return nil }
        return invite.candidates.first(where: { $0.id == selectedCandidateID })
    }

    var body: some View {
        NavigationStack {
            Form {
                scannerSection
                pasteSection
                if let parseError {
                    errorSection(parseError)
                }
                if let invite {
                    inviteSummarySection(invite)
                    candidateSection(invite)
                    actionSection
                }
                if let pairingError {
                    errorSection(pairingError)
                }
            }
            .hmFormBackground()
            .hmEnableInteractivePop()
            .navigationTitle("配对远程电脑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("返回", systemImage: "chevron.backward") {
                        pairingTask?.cancel()
                        closeUtility()
                    }
                    .accessibilityLabel("返回")
                    .disabled(isPairing)
                }
            }
        }
        .tint(HMColor.accent)
        .interactiveDismissDisabled(isPairing)
        .hmInteractiveDismissOnSwipe()
        // 必须包裹 hmInteractiveDismissOnSwipe，配对中禁用根页左缘右滑退出。
        .environment(\.hmDismissDisabled, isPairing)
        .onDisappear { pairingTask?.cancel() }
        .fullScreenCover(isPresented: $showScanner) {
            AIHubQRScannerScreen { code in
                handleScanned(code)
            }
        }
    }

    /// 自管右侧整页 overlay 下走向右滑出；非 overlay（如 repair  sheet）回退 dismiss。
    private func closeUtility() {
        HMHaptics.tap()
        if let dismissScreen { dismissScreen() } else { dismiss() }
    }

    private func sectionHeader(_ title: String) -> some View {
        return Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(HMColor.textSecondary)
            .tracking(0.4)
    }

    private func sectionFooter(_ text: String) -> some View {
        return Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(HMColor.textTertiary)
            .lineSpacing(2)
    }

    private func errorSection(_ message: String) -> some View {
        return Section {
            HMNotice(text: message, tone: .error, icon: "exclamationmark.triangle.fill")
                .listRowInsets(EdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4))
                .listRowBackground(Color.clear)
        }
    }

    private var scannerSection: some View {
        return Section {
            Button {
                HMHaptics.tap()
                pairingError = nil
                showScanner = true
            } label: {
                HStack(spacing: 10) {
                    HMIconTile(systemName: "qrcode.viewfinder", tint: HMColor.accent, size: 32, iconSize: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("扫码配对")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                        Text("扫描电脑面板上的 AI Hub 配对二维码")
                            .font(.system(size: 12))
                            .foregroundStyle(HMColor.textSecondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(HMColor.textTertiary)
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isPairing)
            .accessibilityLabel("扫码配对")
        } header: {
            sectionHeader("扫码配对")
        } footer: {
            sectionFooter("相机只识别 dshpair:// 配对二维码；配对成功后二维码即失效。")
        }
    }

    private var pasteSection: some View {
        return Section {
            TextField("粘贴 dshpair://v1?... 或配对二维码中的 JSON", text: $inviteText, axis: .vertical)
                .font(.system(size: 13, weight: .regular, design: .monospaced))
                .lineLimit(4...8)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(isPairing)
                .onChange(of: inviteText) { _, _ in
                    if invite != nil {
                        invite = nil
                        selectedCandidateID = nil
                        pairingError = nil
                    }
                }
                .accessibilityLabel("粘贴配对链接或 JSON")
            Button {
                parseInviteText()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "text.magnifyingglass")
                    Text("解析配对内容")
                    Spacer(minLength: 4)
                }
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(HMColor.accent)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isPairing || inviteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("解析配对内容")
        } header: {
            sectionHeader("粘贴配对链接")
        } footer: {
            sectionFooter("可粘贴电脑面板提供的 dshpair://v1?... 链接，或原始配对 JSON。配对内容只在内存中解析，不会保存原始二维码或票据。")
        }
    }

    private func infoRow(icon: String, title: String, value: String, monospaced: Bool = false) -> some View {
        return HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HMColor.textTertiary)
                .frame(width: 18)
            Text(title)
                .font(.system(size: 14))
                .foregroundStyle(HMColor.textSecondary)
            Spacer(minLength: 8)
            Text(value)
                .font(monospaced ? .system(size: 13.5, weight: .medium, design: .monospaced)
                                 : .system(size: 14.5, weight: .semibold))
                .foregroundStyle(HMColor.textPrimary)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
    }

    private func inviteSummarySection(_ invite: AIHubPairingInvite) -> some View {
        return Section {
            infoRow(icon: "desktopcomputer", title: "电脑名称", value: invite.name)
            infoRow(icon: "number", title: "实例号", value: invite.maskedInstanceId, monospaced: true)
            HMNotice(text: "配对成功后二维码即失效；配对内容含一次性票据，请勿截图或分享。", tone: .warning, icon: "exclamationmark.triangle.fill")
                .listRowInsets(EdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4))
                .listRowBackground(Color.clear)
        } header: {
            sectionHeader("确认配对")
        } footer: {
            sectionFooter("请确认电脑名称与下面的连接地址。当前版本只支持局域网、VPN 或手填直连地址。")
        }
    }

    private func candidateSection(_ invite: AIHubPairingInvite) -> some View {
        return Section {
            ForEach(invite.candidates) { candidate in
                let selected = candidate.id == selectedCandidateID
                Button {
                    HMHaptics.select()
                    selectedCandidateID = candidate.id
                    pairingError = nil
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(selected ? HMColor.accent : HMColor.textTertiary)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(candidate.displayAddress)
                                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                                .foregroundStyle(HMColor.textPrimary)
                                .lineLimit(1)
                            Text(candidate.label)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(HMColor.textSecondary)
                            if candidate.urlString != candidate.displayAddress {
                                Text(candidate.urlString)
                                    .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                                    .foregroundStyle(HMColor.textTertiary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isPairing)
                .accessibilityLabel("\(candidate.label)，\(candidate.urlString)\(selected ? "，已选" : "")")
            }
        } header: {
            sectionHeader("连接地址（\(invite.candidates.count)）")
        } footer: {
            sectionFooter("按顺序列出局域网/手填直连、IPv6 直连与 routes 中的 HTTP 线路；公网域名或 TryCloudflare 临时隧道可能经外部隧道转发，不一定是局域网直连。已忽略 relay/public 与 TCP 路由。")
        }
    }

    private var actionSection: some View {
        return Section {
            Button {
                startPairing()
            } label: {
                HStack(spacing: 8) {
                    if isPairing {
                        ProgressView()
                            .controlSize(.small)
                            .tint(HMColor.brandOn)
                    }
                    Text(isPairing ? "正在配对…" : "配对并连接")
                        .font(.system(size: 15.5, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(HMButtonStyle(kind: .primary, height: 50, fullWidth: true))
            .disabled(isPairing || selectedCandidate == nil)
            .listRowInsets(EdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4))
            .listRowBackground(Color.clear)
            .accessibilityLabel(isPairing ? "正在配对" : "配对并连接")
        } footer: {
            sectionFooter("将向选中的直连地址发送加密配对请求；成功后设备密钥与凭据只保存在本机 Keychain。取消不会保存任何凭据。")
        }
    }

    private func parseInviteText() {
        guard !isPairing else { return }
        do {
            let parsed = try AIHubPairingInvite.parse(inviteText)
            invite = parsed
            selectedCandidateID = parsed.candidates.first?.id
            parseError = nil
            pairingError = nil
            HMHaptics.success()
        } catch {
            invite = nil
            selectedCandidateID = nil
            pairingError = nil
            parseError = error.localizedDescription
            HMHaptics.error()
        }
    }

    private func handleScanned(_ code: String) {
        showScanner = false
        guard !isPairing else { return }
        do {
            let parsed = try AIHubPairingInvite.parse(code)
            invite = parsed
            selectedCandidateID = parsed.candidates.first?.id
            parseError = nil
            pairingError = nil
            HMHaptics.success()
        } catch {
            invite = nil
            selectedCandidateID = nil
            pairingError = nil
            parseError = error.localizedDescription
            HMHaptics.error()
        }
    }

    private func friendlyPairingMessage(_ error: AIHubDirectError) -> String {
        switch error {
        case .unauthorized:
            return "\(error.localizedDescription) 这张二维码为一次性，请重新出码后再试。"
        case .rateLimited:
            return error.localizedDescription
        case .network:
            return error.localizedDescription
        case .http(let status, _, _, _):
            if status >= 500 { return "电脑端配对服务暂时不可用（HTTP \(status)），请稍后重试。" }
            return error.localizedDescription
        default:
            return error.localizedDescription
        }
    }

    private func startPairing() {
        guard !isPairing, let invite, let candidate = selectedCandidate else { return }
        pairingTask?.cancel()
        HMHaptics.tap()
        isPairing = true
        pairingError = nil
        parseError = nil

        let targetID = repairProfileID ?? registry.targetProfileID(instanceId: invite.instanceId, baseURL: candidate.url)
        let profileKey = targetID.uuidString
        let previousRaw = KeychainStore.readAIHubCredential(profileID: profileKey)
        let registry = registry

        pairingTask = Task { @MainActor in
            defer { isPairing = false }
            do {
                let credentials = try await AIHubDirectClient.pair(baseURL: candidate.url,
                                                                  ticketBase64URL: invite.ticket,
                                                                  instanceId: invite.instanceId)
                guard !Task.isCancelled else { return }
                do {
                    try credentials.save(profileID: profileKey)
                } catch {
                    if let previousRaw {
                        try? KeychainStore.saveAIHubCredential(previousRaw, profileID: profileKey)
                    } else {
                        AIHubPairedCredentials.delete(profileID: profileKey)
                    }
                    guard !Task.isCancelled else { return }
                    pairingError = "配对已在电脑端成功，但保存本机凭据失败：\(error.localizedDescription)。请重新出码再配对。"
                    self.invite = nil
                    selectedCandidateID = nil
                    inviteText = ""
                    HMHaptics.error()
                    return
                }
                if Task.isCancelled {
                    if let previousRaw {
                        try? KeychainStore.saveAIHubCredential(previousRaw, profileID: profileKey)
                    } else {
                        AIHubPairedCredentials.delete(profileID: profileKey)
                    }
                    return
                }

                registry.upsertPaired(profileID: targetID,
                                      name: invite.name,
                                      baseURL: candidate.url,
                                      instanceId: invite.instanceId,
                                      candidates: invite.candidates)
                HMHaptics.success()
                self.invite = nil
                selectedCandidateID = nil
                inviteText = ""
                closeUtility()
            } catch let error as AIHubDirectError {
                guard !Task.isCancelled else { return }
                HMHaptics.error()
                pairingError = friendlyPairingMessage(error)
                if case .unauthorized = error {
                    self.invite = nil
                    selectedCandidateID = nil
                    inviteText = ""
                }
            } catch {
                guard !Task.isCancelled else { return }
                HMHaptics.error()
                pairingError = "配对失败：\(error.localizedDescription)"
            }
        }
    }
}
