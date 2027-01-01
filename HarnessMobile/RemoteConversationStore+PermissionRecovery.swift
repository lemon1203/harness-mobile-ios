import Foundation

/// build 135：远程权限加载恢复策略（纯逻辑；RemoteChatView 与回放/测试同口径）。
enum RemotePermissionRecoveryPolicy {
    /// 门控阻塞时的短退避（毫秒）：仅 gate blocked 使用，用尽后只等显式触发点（状态变化/发送结束/打开面板）。
    static let gateRetryDelaysMilliseconds: [Int] = [500, 1500, 3000]

    /// 已用退避次数 → 下一次延迟（毫秒）；nil 表示退避已用尽。
    static func nextGateRetryDelayMilliseconds(retriesUsed: Int) -> Int? {
        guard retriesUsed >= 0, retriesUsed < gateRetryDelaysMilliseconds.count else { return nil }
        return gateRetryDelaysMilliseconds[retriesUsed]
    }

    /// 门控解除后是否应由状态变化触发加载：必须此前确实被 gate 挡住，避免 /health 探测等无关状态变化
    /// 对一次真实失败的加载反复重发；成功（options 非空）/在途/忙时一律不触发。
    static func shouldLoadAfterStateChange(optionsEmpty: Bool,
                                           loadInFlight: Bool,
                                           busy: Bool,
                                           gateBlockedNow: Bool,
                                           previouslyGateBlocked: Bool) -> Bool {
        guard optionsEmpty, !loadInFlight, !busy, !gateBlockedNow else { return false }
        return previouslyGateBlocked
    }

    /// 门控阻塞时是否应安排下一次退避：仅 options 仍空、无加载在途/未忙、当前没有待触发退避且退避未用尽。
    static func shouldScheduleGateRetry(optionsEmpty: Bool,
                                        loadInFlight: Bool,
                                        busy: Bool,
                                        alreadyPending: Bool,
                                        retriesUsed: Int) -> Bool {
        guard optionsEmpty, !loadInFlight, !busy, !alreadyPending else { return false }
        return nextGateRetryDelayMilliseconds(retriesUsed: retriesUsed) != nil
    }
}

@MainActor
extension RemoteConversationStore {

    // MARK: - 权限加载恢复（build 135：门控跳过不再静默；不改 ModelsPermissions.swift）

    /// 门控/在途/无选项都写诊断：用户「复制远程诊断」能直接看到权限加载为何没跑、跑完为何仍空。
    func loadRemotePermissionWithDiagnostics(trigger: String, attempt: Int) async {
        if let blocked = remotePermissionGate?() {
            recordRemotePermissionLoadSkipped(reason: blocked, trigger: trigger)
            return
        }
        if remotePermissionBusy {
            appendDiagnostic("permission load skipped trigger=\(trigger) attempt=\(attempt) reason=busy")
            return
        }
        appendDiagnostic("permission load start trigger=\(trigger) attempt=\(attempt)")
        await loadRemotePermission()
        guard remotePermissionOptions.isEmpty else { return }
        // 门控可能在发起与真正检查之间翻转（autoSelect 的 load 会短暂置 isLoading）：此时 store 静默返回，
        // 这里补一条真实原因，保证诊断里永远有线索。
        if let blocked = remotePermissionGate?() {
            recordRemotePermissionLoadSkipped(reason: blocked, trigger: trigger)
            return
        }
        let reason = diagnosticReasonText(remotePermissionLoadErrorText)
        appendDiagnostic("permission load empty trigger=\(trigger) attempt=\(attempt) reason=\(reason)")
    }

    /// 记录一次被门控跳过的加载：错误文本给面板显示真实原因，诊断带触发点与原因（不再静默 return）。
    func recordRemotePermissionLoadSkipped(reason: String, trigger: String) {
        remotePermissionLoadErrorText = reason
        appendDiagnostic("permission load skipped trigger=\(trigger) reason=\(diagnosticReasonText(reason))")
    }

    func recordRemotePermissionRetryScheduled(delayMilliseconds: Int, retryNumber: Int) {
        appendDiagnostic("permission retry scheduled retry=\(retryNumber) delay=\(delayMilliseconds)ms")
    }

    func recordRemotePermissionRetryExhausted(retries: Int) {
        appendDiagnostic("permission retry exhausted retries=\(retries)")
    }

    /// 诊断单行化并限长：不写正文/凭据，只带门控或失败原因文本。
    private func diagnosticReasonText(_ raw: String?) -> String {
        let collapsed = (raw ?? "").split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard !collapsed.isEmpty else { return "unknown" }
        return collapsed.count > 80 ? String(collapsed.prefix(80)) + "…" : collapsed
    }
}
