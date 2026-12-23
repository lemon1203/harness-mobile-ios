import SwiftUI
import Foundation

// MARK: - 回收站与归档管理（后端 session-delete 插件：/list、/archive-list、apply restore/unarchive/purge）

private enum SessionManagementTab: String, CaseIterable, Identifiable {
    case trash
    case archive

    var id: String { rawValue }

    var title: String {
        switch self {
        case .trash: return "回收站"
        case .archive: return "归档"
        }
    }

    var icon: String {
        switch self {
        case .trash: return "trash"
        case .archive: return "archivebox"
        }
    }
}

private struct SessionManagementNotice: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let isError: Bool
}

struct SessionManagementView: View {
    @ObservedObject var chat: ChatStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var tab: SessionManagementTab = .trash
    @State private var trashRows: [TrashSessionRow] = []
    @State private var trashLoading = false
    @State private var trashLoaded = false
    @State private var trashError: String?
    @State private var archivePayload: ArchivedSessionsPayload?
    @State private var archiveLoading = false
    @State private var archiveLoaded = false
    @State private var archiveError: String?
    @State private var busyTrashID: String?
    @State private var busyArchiveID: String?
    @State private var notice: SessionManagementNotice?
    @State private var noticeToken = 0
    @State private var purgeTarget: TrashSessionRow?

    private var isCurrentLoading: Bool {
        tab == .trash ? trashLoading : archiveLoading
    }

    private var hasAnyBusy: Bool {
        busyTrashID != nil || busyArchiveID != nil
    }

    var body: some View {
        ZStack {
            HMSheetSurface()
            VStack(spacing: 0) {
                header
                    .padding(.horizontal, HMMetrics.pagePadding)
                    .padding(.top, 8)
                    .padding(.bottom, 8)
                HMSegmentedPicker(
                    options: SessionManagementTab.allCases,
                    selection: $tab,
                    title: { $0.title },
                    icon: { $0.icon }
                )
                .padding(.horizontal, HMMetrics.pagePadding)
                .padding(.bottom, 8)
                if let notice {
                    noticeBanner(notice)
                        .padding(.horizontal, HMMetrics.pagePadding)
                        .padding(.bottom, 6)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        switch tab {
                        case .trash:
                            trashContent
                        case .archive:
                            archiveContent
                        }
                    }
                    .padding(.horizontal, HMMetrics.pagePadding)
                    .padding(.top, 4)
                    .padding(.bottom, 28)
                    .frame(maxWidth: 700)
                    .frame(maxWidth: .infinity)
                }
                .refreshable { await refreshCurrent() }
            }
        }
        .hmSolidSheet()
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task { await loadTrash() }
        .onChange(of: tab) { _, newValue in
            guard newValue == .archive, !archiveLoaded, !archiveLoading else { return }
            Task { await loadArchive() }
        }
        .sheet(item: $purgeTarget) { row in
            TrashPurgeConfirmSheet(row: row, onConfirm: {
                purgeTarget = nil
                Task { await purge(row) }
            })
        }
    }

    // MARK: 头部

    private var header: some View {
        HStack(alignment: .center, spacing: 11) {
            HMIconTile(systemName: "archivebox.fill", tint: HMColor.accent, size: 38, iconSize: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text("回收站与归档")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(HMColor.textPrimary)
                Text("恢复误删会话 · 管理已归档会话")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Spacer(minLength: 4)
            Button {
                HMHaptics.tap()
                Task { await refreshCurrent() }
            } label: {
                Group {
                    if isCurrentLoading {
                        ProgressView()
                            .controlSize(.small)
                            .tint(HMColor.textSecondary)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                    }
                }
                .frame(width: 36, height: 36)
                .hmSolid(in: Circle(), fill: HMColor.surface, stroke: HMColor.hairline, shadow: false)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .disabled(isCurrentLoading || hasAnyBusy)
            .accessibilityLabel(isCurrentLoading ? "正在刷新列表" : "刷新列表")

            Button {
                HMHaptics.tap()
                dismiss()
            } label: {
                Text("完成")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(HMColor.fillSoft, in: Capsule())
                    .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    .contentShape(Capsule())
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("关闭回收站与归档")
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private func noticeBanner(_ notice: SessionManagementNotice) -> some View {
        let tint = notice.isError ? HMColor.warning : HMColor.success
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text(notice.text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(HMColor.textPrimary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                HMHaptics.tap()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { self.notice = nil }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(HMColor.textSecondary)
                    .frame(width: 26, height: 26)
                    .background(HMColor.fillSoft, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(HMScaleButtonStyle())
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(HMColor.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(tint.opacity(0.26), lineWidth: 0.9))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    // MARK: 回收站内容

    @ViewBuilder
    private var trashContent: some View {
        if !trashLoaded || (trashLoading && trashRows.isEmpty) {
            loadingView("正在读取回收站…")
        } else if let error = trashError, trashRows.isEmpty {
            HMStateCard(
                icon: "exclamationmark.triangle.fill",
                title: "无法读取回收站",
                message: error,
                tint: HMColor.warning,
                actionTitle: "重试",
                action: { Task { await loadTrash() } }
            )
        } else {
            if let error = trashError {
                inlineError(error, retry: { Task { await loadTrash() } })
            }
            if trashRows.isEmpty {
                HMStateCard(
                    icon: "trash",
                    title: "回收站是空的",
                    message: "长按侧栏会话选择「移入回收站」后会出现在这里；可恢复到原工作区继续查看，也可单独彻底删除。",
                    tint: HMColor.textSecondary
                )
            } else {
                HStack(spacing: 6) {
                    Text("\(trashRows.count) 项")
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(HMColor.textSecondary)
                    Spacer(minLength: 4)
                    Text("恢复会放回原工作区 · 彻底删除不可恢复")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(HMColor.textTertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .padding(.horizontal, 4)
                ForEach(trashRows) { row in
                    trashRow(row)
                }
            }
        }
    }

    @ViewBuilder
    private func trashRow(_ row: TrashSessionRow) -> some View {
        let busy = busyTrashID == row.id
        let locked = hasAnyBusy
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                HMIconTile(systemName: "trash.fill", tint: HMColor.textSecondary, size: 34, iconSize: 13)
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.displayTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 6) {
                        if row.wasArchived {
                            HMBadge(text: "来自归档", tint: HMColor.accent)
                        }
                        Text("删除于 \(formatTimestamp(row.deletedAt))")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if busy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(HMColor.accent)
                        .padding(.top, 3)
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                metaRow(icon: "folder", text: workspaceLabel(for: row))
                HStack(spacing: 12) {
                    if let size = trashSizeText(row) {
                        metaInline(icon: "internaldrive", text: size)
                    }
                    if let count = row.subagentCount, count > 0 {
                        metaInline(icon: "square.stack", text: "含 \(count) 个子会话")
                    }
                    if let stranded = row.strandedSubagents, stranded > 0 {
                        metaInline(icon: "exclamationmark.triangle", text: "\(stranded) 个子会话未随组")
                    }
                }
            }

            HStack(spacing: 8) {
                rowActionButton(title: busy ? "恢复中…" : "恢复", icon: "arrow.uturn.backward", tint: HMColor.accent, emphasis: true, disabled: locked) {
                    Task { await restore(row) }
                }
                rowActionButton(title: "彻底删除…", icon: "trash.fill", tint: HMColor.danger, emphasis: false, disabled: locked) {
                    HMHaptics.tap()
                    purgeTarget = row
                }
            }
        }
        .padding(13)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
        .accessibilityElement(children: .contain)
    }

    // MARK: 归档内容

    @ViewBuilder
    private var archiveContent: some View {
        if !archiveLoaded || (archiveLoading && archivePayload == nil) {
            loadingView("正在读取归档列表…")
        } else if let error = archiveError, archivePayload == nil {
            HMStateCard(
                icon: "exclamationmark.triangle.fill",
                title: "无法读取归档列表",
                message: error,
                tint: HMColor.warning,
                actionTitle: "重试",
                action: { Task { await loadArchive() } }
            )
        } else if let payload = archivePayload {
            if let error = archiveError {
                inlineError(error, retry: { Task { await loadArchive() } })
            }
            if !payload.available {
                HMStateCard(
                    icon: "archivebox",
                    title: "归档清单暂不可用",
                    message: "当前宿主未提供归档清单（available = false），或该能力尚未就绪。活动会话不受影响；已归档会话仍保持隐藏，可稍后重试。",
                    tint: HMColor.textSecondary,
                    actionTitle: "重试",
                    action: { Task { await loadArchive() } }
                )
            } else if payload.rows.isEmpty {
                HMStateCard(
                    icon: "archivebox",
                    title: "暂无归档会话",
                    message: "归档后的会话会出现在这里；空白或尚未落盘的会话不会被归档清单收录，这是正常情况。",
                    tint: HMColor.textSecondary
                )
            } else {
                archiveSummary(payload)
                ForEach(payload.rows) { row in
                    archiveRow(row)
                }
            }
        } else {
            loadingView("正在读取归档列表…")
        }
    }

    private func archiveSummary(_ payload: ArchivedSessionsPayload) -> some View {
        return HStack(spacing: 6) {
            Text("\(payload.rows.count) 个归档会话")
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(HMColor.textSecondary)
            if let total = payload.totalBytes, total > 0 {
                Text("· 合计 \(formatBytes(total))")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(HMColor.textTertiary)
            }
            Spacer(minLength: 4)
            Text("取消归档后回到原工作区")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(HMColor.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private func archiveRow(_ row: ArchivedSessionRow) -> some View {
        let busy = busyArchiveID == row.sessionID
        let locked = hasAnyBusy
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                HMIconTile(systemName: row.subagent ? "square.stack" : "archivebox.fill", tint: HMColor.textSecondary, size: 34, iconSize: 13)
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.displayTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(HMColor.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 6) {
                        if row.subagent {
                            HMBadge(text: "子代理", tint: HMColor.warning)
                        }
                        if row.cold {
                            HMBadge(text: "冷会话", tint: HMColor.textSecondary)
                        }
                        if let label = row.label, label != row.displayTitle {
                            HMBadge(text: label, tint: HMColor.accent)
                        }
                        Text("更新于 \(formatTimestamp(row.updatedAt))")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if busy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(HMColor.accent)
                        .padding(.top, 3)
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                metaRow(icon: "folder", text: workspaceLabel(forArchive: row))
                HStack(spacing: 12) {
                    metaInline(icon: "internaldrive", text: archiveSizeText(row))
                    if let source = row.updatedAtSource {
                        metaInline(icon: "clock", text: source == "created" ? "按创建时间排序" : "按最后提问排序")
                    }
                }
            }

            HStack(spacing: 8) {
                rowActionButton(title: busy ? "处理中…" : "取消归档", icon: "arrow.uturn.backward", tint: HMColor.accent, emphasis: true, disabled: locked) {
                    Task { await unarchive(row) }
                }
                rowActionButton(title: "移入回收站", icon: "trash", tint: HMColor.textSecondary, emphasis: false, disabled: locked) {
                    Task { await trashArchived(row) }
                }
            }
        }
        .padding(13)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
        .accessibilityElement(children: .contain)
    }

    // MARK: 行组件

    private func rowActionButton(title: String, icon: String, tint: Color, emphasis: Bool, disabled: Bool, action: @escaping () -> Void) -> some View {
        return Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(tint.opacity(emphasis ? 0.12 : 0.07), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(emphasis ? 0.24 : 0.18), lineWidth: 0.8))
            .contentShape(Capsule())
            .opacity(disabled ? 0.45 : 1)
        }
        .buttonStyle(HMScaleButtonStyle())
        .disabled(disabled)
        .accessibilityLabel(title)
    }

    private func metaRow(icon: String, text: String) -> some View {
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(HMColor.textTertiary)
                .frame(width: 14)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func metaInline(icon: String, text: String) -> some View {
        return HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(HMColor.textTertiary)
            Text(text)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(HMColor.textSecondary)
                .lineLimit(1)
        }
    }

    private func loadingView(_ text: String) -> some View {
        return VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
                .tint(HMColor.accent)
            Text(text)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 52)
    }

    private func inlineError(_ message: String, retry: @escaping () -> Void) -> some View {
        return HStack(alignment: .top, spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HMColor.warning)
                .padding(.top, 1)
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(HMColor.textPrimary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                HMHaptics.tap()
                retry()
            } label: {
                Text("重试")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HMColor.accent)
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(HMColor.accentSoft, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(HMScaleButtonStyle())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(HMColor.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(HMColor.warning.opacity(0.2), lineWidth: 0.8))
    }

    // MARK: 数据加载与操作

    @MainActor
    private func refreshCurrent() async {
        if tab == .trash { await loadTrash() } else { await loadArchive() }
    }

    @MainActor
    private func loadTrash() async {
        guard !trashLoading else { return }
        trashLoading = true
        defer {
            trashLoading = false
            trashLoaded = true
        }
        do {
            trashRows = try await chat.listTrashedSessions()
            trashError = nil
        } catch {
            trashError = error.localizedDescription
        }
    }

    @MainActor
    private func loadArchive() async {
        guard !archiveLoading else { return }
        archiveLoading = true
        defer {
            archiveLoading = false
            archiveLoaded = true
        }
        do {
            archivePayload = try await chat.listArchivedSessions()
            archiveError = nil
        } catch {
            archiveError = error.localizedDescription
        }
    }

    @MainActor
    private func restore(_ row: TrashSessionRow) async {
        guard !hasAnyBusy else { return }
        busyTrashID = row.id
        defer { busyTrashID = nil }
        do {
            _ = try await chat.restoreTrashedSession(trashEntryID: row.id, originalSessionID: row.sessionID)
            trashRows.removeAll { $0.id == row.id }
            HMHaptics.success()
            if row.wasArchived {
                showNotice("已恢复「\(row.displayTitle)」到归档列表，可在「归档」中取消归档。", isError: false)
                if archiveLoaded { await loadArchive() }
            } else {
                showNotice("已恢复「\(row.displayTitle)」，会话已回到原工作区列表，可从侧栏打开查看。", isError: false)
            }
        } catch {
            HMHaptics.error()
            showNotice(error.localizedDescription, isError: true)
        }
    }

    @MainActor
    private func purge(_ row: TrashSessionRow) async {
        guard !hasAnyBusy else { return }
        busyTrashID = row.id
        defer { busyTrashID = nil }
        do {
            let outcome = try await chat.purgeSession(trashEntryID: row.id)
            trashRows.removeAll { $0.id == row.id }
            HMHaptics.success()
            var message = "已永久删除「\(row.displayTitle)」，无法恢复。"
            if let freed = outcome.freedBytes, freed > 0 {
                message += "释放 \(formatBytes(freed))。"
            }
            showNotice(message, isError: false)
        } catch {
            HMHaptics.error()
            showNotice(error.localizedDescription, isError: true)
        }
    }

    @MainActor
    private func unarchive(_ row: ArchivedSessionRow) async {
        guard !hasAnyBusy else { return }
        busyArchiveID = row.sessionID
        defer { busyArchiveID = nil }
        do {
            _ = try await chat.unarchiveSession(sessionId: row.sessionID)
            archivePayload = archivePayload?.removing(sessionID: row.sessionID)
            HMHaptics.success()
            showNotice("已取消归档「\(row.displayTitle)」，会话已回到原工作区，可从侧栏打开。", isError: false)
        } catch {
            HMHaptics.error()
            showNotice(error.localizedDescription, isError: true)
        }
    }

    @MainActor
    private func trashArchived(_ row: ArchivedSessionRow) async {
        guard !hasAnyBusy else { return }
        busyArchiveID = row.sessionID
        defer { busyArchiveID = nil }
        do {
            _ = try await chat.moveSessionToTrash(id: row.sessionID)
            archivePayload = archivePayload?.removing(sessionID: row.sessionID)
            HMHaptics.success()
            showNotice("已将「\(row.displayTitle)」移入回收站，可在「回收站」中恢复或彻底删除。", isError: false)
            if trashLoaded { await loadTrash() }
        } catch {
            HMHaptics.error()
            showNotice(error.localizedDescription, isError: true)
        }
    }

    @MainActor
    private func showNotice(_ text: String, isError: Bool) {
        noticeToken &+= 1
        let token = noticeToken
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            notice = SessionManagementNotice(text: text, isError: isError)
        }
        if !isError {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                guard noticeToken == token else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { notice = nil }
            }
        }
    }

    // MARK: 文案与格式

    private func formatBytes(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        formatter.includesUnit = true
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: Int64(max(0, bytes)))
    }

    private func trashSizeText(_ row: TrashSessionRow) -> String? {
        let group = row.groupBytes ?? 0
        let single = row.sizeBytes ?? 0
        if group > 0 { return "占用 \(formatBytes(group))" }
        if single > 0 { return "占用 \(formatBytes(single))" }
        return nil
    }

    private func archiveSizeText(_ row: ArchivedSessionRow) -> String {
        if let size = row.sizeBytes, size > 0 { return formatBytes(size) }
        return "大小未知"
    }

    private func formatTimestamp(_ raw: Double?) -> String {
        guard let raw, raw > 0 else { return "时间未知" }
        let seconds = raw > 100_000_000_000 ? raw / 1000 : raw
        let date = Date(timeIntervalSince1970: seconds)
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        if calendar.isDateInToday(date) {
            formatter.dateFormat = "今天 HH:mm"
        } else if calendar.isDateInYesterday(date) {
            formatter.dateFormat = "昨天 HH:mm"
        } else if calendar.component(.year, from: date) == calendar.component(.year, from: Date()) {
            formatter.dateFormat = "M月d日 HH:mm"
        } else {
            formatter.dateFormat = "yyyy年M月d日 HH:mm"
        }
        return formatter.string(from: date)
    }

    private func workspaceLabel(for row: TrashSessionRow) -> String {
        if row.workspaceMissing { return "原工作区已不存在" }
        if let wid = row.workspaceID, let match = chat.workspaces.first(where: { $0.id == wid }) {
            return match.title
        }
        if let wid = row.workspaceID, !wid.isEmpty {
            return "工作区 \(wid.prefix(8))…"
        }
        let normalized = ChatStore.normalizedSessionPath(row.projectDir)
        if !normalized.isEmpty, let match = chat.workspaces.first(where: { ChatStore.normalizedSessionPath($0.path) == normalized }) {
            return match.title
        }
        let last = (row.projectDir as NSString).lastPathComponent
        return last.isEmpty ? "未知原工作区" : last
    }

    private func workspaceLabel(forArchive row: ArchivedSessionRow) -> String {
        let normalized = ChatStore.normalizedSessionPath(row.projectDir)
        if !normalized.isEmpty, let match = chat.workspaces.first(where: { ChatStore.normalizedSessionPath($0.path) == normalized }) {
            return match.title
        }
        let last = (row.projectDir as NSString).lastPathComponent
        return last.isEmpty ? "未知原工作区" : last
    }
}

// MARK: - 回收站条目彻底删除确认

private struct TrashPurgeConfirmSheet: View {
    let row: TrashSessionRow
    let onConfirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            HMSheetSurface()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    titleCard
                    consequencesCard
                    infoCard
                    buttons
                }
                .padding(.horizontal, HMMetrics.pagePadding)
                .padding(.top, 10)
                .padding(.bottom, 20)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
        }
        .hmSolidSheet()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 11) {
            HMIconTile(systemName: "trash.fill", tint: HMColor.warning, size: 42, iconSize: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text("彻底删除回收站条目？")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(HMColor.textPrimary)
                Text("此操作不可撤销，请确认要永久删除")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(HMColor.textSecondary)
            }
            Spacer(minLength: 6)
            Button {
                HMHaptics.tap()
                dismiss()
            } label: {
                Text("取消")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(HMColor.fillSoft, in: Capsule())
                    .overlay(Capsule().strokeBorder(HMColor.hairline, lineWidth: 0.8))
                    .contentShape(Capsule())
            }
            .buttonStyle(HMScaleButtonStyle())
        }
        .padding(.top, 4)
    }

    private var titleCard: some View {
        HStack(alignment: .top, spacing: 10) {
            HMIconTile(systemName: "bubble.left.fill", tint: HMColor.textSecondary, size: 30, iconSize: 12)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.displayTitle)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HMBadge(text: row.wasArchived ? "回收站条目 · 来自归档" : "回收站条目", tint: HMColor.warning)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hmCard(radius: 16, fill: HMColor.surface, shadow: false)
    }

    private var consequencesCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            consequenceRow(icon: "xmark.octagon.fill", text: "永久删除该会话的日志与投影缓存，无法恢复")
            HMDivider(leadingInset: 38)
            consequenceRow(icon: "square.stack", text: "同时删除该会话的子会话组")
            HMDivider(leadingInset: 38)
            consequenceRow(icon: "paperclip", text: "同时删除仅被该会话占用的附件")
        }
        .padding(.vertical, 2)
        .hmCard(radius: 18, fill: HMColor.surface, shadow: false)
    }

    private func consequenceRow(icon: String, text: String) -> some View {
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(HMColor.danger)
                .frame(width: 18)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(HMColor.textPrimary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
    }

    private var infoCard: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(HMColor.accent)
                .padding(.top, 1)
            Text("该条目已在回收站中。只想暂时移除时无需彻底删除；彻底清除后无法再从回收站恢复。")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(HMColor.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(HMColor.accentSoft.opacity(0.7), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(HMColor.accent.opacity(0.18), lineWidth: 0.8))
    }

    private var buttons: some View {
        VStack(spacing: 10) {
            Button(role: .destructive) {
                HMHaptics.warning()
                onConfirm()
                dismiss()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "trash.fill")
                        .font(.system(size: 13, weight: .semibold))
                    Text("永久删除（无法恢复）")
                }
            }
            .buttonStyle(HMButtonStyle(kind: .destructive, height: 50))
            .accessibilityLabel("永久删除该回收站条目，无法恢复")
            .accessibilityHint("同时删除该会话的子会话组与独占附件")

            Button {
                HMHaptics.tap()
                dismiss()
            } label: {
                Text("取消")
            }
            .buttonStyle(HMButtonStyle(kind: .secondary, height: 48))
            .accessibilityLabel("取消，不删除")
        }
        .padding(.top, 2)
    }
}
