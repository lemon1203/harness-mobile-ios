#!/usr/bin/env python3
"""build 135 归档列表韧性回放：瞬时失败保留旧数据 + 静默补取一次 + 仅在归档区域提示 + 源码不变量。

现场 bug（截图 13:18）：根页远程列表上方出现全宽黄色警告「归档列表暂不可用，请稍后重试。」，
刷新或切源后消失。根因：`RemoteConnectionState.runRefreshPass` 里归档列表（次要数据）任一瞬时失败
就 `archivedSessions = archivedRows`（空）并 `archivedGroupingNotice = archivedFailure`，
而 `HMRootRemoteWorkspaceList.remoteArchivedNotices` 把它渲染成全宽 HMNotice；下一次成功即清空。

修复口径（与 Swift 同口径镜像）：
- 瞬时失败（非 permissionDenied）：保留上次成功 `archivedSessions`，合并分组按保留数据重建，
  不返回 `.partial`、不写动作错误；`archivedGroupingNotice` 仅在确实无可用归档数据时保留原因；
- 静默补取一次 archived（600ms，只重取归档；新权威刷新/重新配对/凭据失效即作废；不重新排程防风暴）；
- 仅当用户切到「已归档」筛选且无可用归档数据时，在归档区域显示原因 + 重试（只重取归档）；
- 权限不足沿用既有明示口径（清空归档 + 原因 + `.partial`），但提示只在「已归档」区域出现，不影响主列表；
- 成功时清 `archivedGroupingNotice`；`workspaceGroupingNotice`（工作区降级未分组）语义不变。

不编译 Swift，仅 Python 镜像 + 源码级不变量。
"""

from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

checks = 0
failures = []


def check(label, ok):
    global checks
    checks += 1
    if ok:
        print(f"PASS {label}")
    else:
        print(f"FAIL {label}")
        failures.append(label)


def read(rel):
    return (ROOT / rel).read_text(encoding="utf-8")


# --------------------------------------------------------------------------
# 1) 纯逻辑镜像（runRefreshPass 归档分支 + performArchivedRetry）
# --------------------------------------------------------------------------

TRANSIENT_TEXT = "归档列表暂不可用，请稍后重试。"
WORKSPACE_DEGRADED_TEXT = "工作区列表暂不可用，已按「未分组」显示会话。"
ARCHIVED_RETRY_DELAY_MS = 600


def permission_denied_archived_text(required="session.read"):
    """镜像 `"归档列表暂不可用：" + permissionDeniedText(required:message:)` 的拼接口径。"""
    return "归档列表暂不可用：当前配对权限不足，缺少 %s 权限。请在电脑端插件把本设备调到「完整」档" \
           "（或重新以完整权限配对）后再试；已有列表仍保留。" % required


class ArchiveListSim:
    """镜像 RemoteConnectionState 的归档分支 / 静默补偿 / 显式重试。"""

    def __init__(self):
        self.archived = []            # published archivedSessions
        self.notice = None            # published archivedGroupingNotice
        self.combined_archived = []   # 参与 combinedWorkspaceGroups 的归档行
        self.pending_retry_at = None  # 待触发补偿的到期时刻（ms）
        self.retry_token = 0
        self.in_flight = False
        self.retrying = False
        self.auto_retries = 0
        self.auto_retry_failures = 0
        self.notice_history = []
        # 连接/门控状态
        self.online = True
        self.loading = False
        self.needs_repair = False
        self.has_client = True
        self.workspace_notice = None
        self.archived_action_error = None

    # ---- 第 1 层：一轮权威刷新（runRefreshPass） ----

    def run_refresh_pass(self, now, active_rows, archived_result,
                         workspace_failure=None, workspace_degraded=False):
        """archived_result: ('ok', rows) | ('permissionDenied', None) | ('transient', None)。

        返回 (outcome_kind, message, has_pending_retry_after)。
        """
        # 新一轮权威刷新接管归档：作废上一轮尚未执行/在途的补偿。
        self.cancel_retry()
        archived_rows = []
        archived_failure = None
        archived_permission_denied = False
        kind, rows = archived_result
        if kind == "ok":
            active_ids = {r["id"] for r in active_rows}
            archived_rows = [r for r in rows if r["id"] not in active_ids]
        elif kind == "permissionDenied":
            archived_failure = permission_denied_archived_text()
            archived_permission_denied = True
        else:
            archived_failure = TRANSIENT_TEXT

        if archived_failure is not None:
            if archived_permission_denied:
                display_rows = []
                display_notice = archived_failure
            else:
                display_rows = list(self.archived)
                display_notice = archived_failure if not self.archived else None
        else:
            display_rows = list(archived_rows)
            display_notice = None

        # 主列表/工作区语义不变。
        self.workspace_notice = None
        if workspace_failure is not None:
            self.workspace_notice = workspace_failure
        elif workspace_degraded:
            self.workspace_notice = WORKSPACE_DEGRADED_TEXT

        self.archived = display_rows
        self.notice = display_notice
        if display_notice != (self.notice_history[-1] if self.notice_history else None):
            self.notice_history.append(display_notice)
        self.combined_archived = list(display_rows)

        if archived_failure is not None and not archived_permission_denied:
            self._schedule_retry(now)
        else:
            self.cancel_retry()

        if workspace_failure is not None:
            return ("partial", workspace_failure)
        if workspace_degraded:
            return ("partial", WORKSPACE_DEGRADED_TEXT)
        if archived_permission_denied:
            return ("partial", archived_failure)
        return ("success", None)

    # ---- 第 2 层：补偿调度 / 执行 ----

    def cancel_retry(self):
        self.pending_retry_at = None
        self.retry_token += 1
        self.in_flight = False
        self.retrying = False

    def _schedule_retry(self, now):
        self.pending_retry_at = None
        self.retry_token += 1
        if not self.online or self.needs_repair or not self.has_client:
            return
        self.pending_retry_at = now + ARCHIVED_RETRY_DELAY_MS

    def _perform_retry(self, archived_result):
        self.in_flight = True
        self.retrying = True
        kind, rows = archived_result
        if kind == "ok":
            active_ids = {r["id"] for r in self.current_active}
            self.archived = [r for r in rows if r["id"] not in active_ids]
            self.notice = None
            self.combined_archived = list(self.archived)
        elif kind == "permissionDenied":
            self.archived = []
            self.notice = permission_denied_archived_text()
            self.combined_archived = []
        else:
            # 只补这一次：不再重新排程。
            if not self.archived:
                self.notice = TRANSIENT_TEXT
        if self.notice != (self.notice_history[-1] if self.notice_history else None):
            self.notice_history.append(self.notice)
        self.in_flight = False
        self.retrying = False

    def fire_due_retry(self, now, archived_result, active_rows=None):
        """时钟推进到点：镜像 permission/archived 补偿 Task 的 sleep 后回调。"""
        if self.pending_retry_at is None or now < self.pending_retry_at:
            return False
        self.pending_retry_at = None
        self.current_active = list(active_rows or [])
        if not (not self.in_flight and not self.loading and not self.needs_repair
                and self.online and self.has_client):
            return False
        self.auto_retries += 1
        self._perform_retry(archived_result)
        if archived_result[0] == "transient":
            self.auto_retry_failures += 1
        return True

    def retry_archived_list(self, now, archived_result, active_rows=None):
        """镜像用户显式重试 retryArchivedList()（归档区域「重试」）。"""
        if (self.loading or self.needs_repair or not self.online or not self.has_client
                or self.in_flight):
            return False
        self.pending_retry_at = None
        self.retry_token += 1
        self.current_active = list(active_rows or [])
        self._perform_retry(archived_result)
        return True


def row(sid, running=False):
    return {"id": sid, "running": running}


# --------------------------------------------------------------------------
# 2) 场景断言
# --------------------------------------------------------------------------

def run_scenarios():
    A1, A2, A3 = row("a1"), row("a2"), row("a3")
    active = [row("s1"), row("s2")]

    # 1) 首次成功：归档入列，无原因，无补偿。
    sim = ArchiveListSim()
    outcome = sim.run_refresh_pass(0, active, ("ok", [A1, A2]))
    check("success: archived rows shown, notice cleared, no retry scheduled",
          outcome == ("success", None)
          and [r["id"] for r in sim.archived] == ["a1", "a2"]
          and sim.notice is None and sim.pending_retry_at is None)
    check("success: combined grouping includes archived rows",
          [r["id"] for r in sim.combined_archived] == ["a1", "a2"])

    # 2) 瞬时失败（已有归档数据）：保留旧数据、不提示、不 partial、静默补取一次。
    outcome = sim.run_refresh_pass(1000, active, ("transient", None))
    check("transient with data: previous archived rows preserved",
          [r["id"] for r in sim.archived] == ["a1", "a2"])
    check("transient with data: no notice (no full-width warning state)",
          sim.notice is None)
    check("transient with data: combined grouping rebuilt from preserved rows",
          [r["id"] for r in sim.combined_archived] == ["a1", "a2"])
    check("transient with data: outcome success (not partial -> no action error)",
          outcome == ("success", None) and sim.archived_action_error is None)
    check("transient with data: one silent retry scheduled at +600ms",
          sim.pending_retry_at == 1600)

    # 3) 补偿到期成功：更新归档、清原因、重建合并分组。
    fired = sim.fire_due_retry(1600, ("ok", [A1, A2, A3]), active)
    check("auto retry success: fires once and updates archived list",
          fired is True and sim.auto_retries == 1
          and [r["id"] for r in sim.archived] == ["a1", "a2", "a3"])
    check("auto retry success: notice cleared and combined grouping updated",
          sim.notice is None
          and [r["id"] for r in sim.combined_archived] == ["a1", "a2", "a3"])
    check("auto retry success: no further pending retry", sim.pending_retry_at is None)

    # 4) 补偿再失败：保留旧数据、不提示、不再重排（防风暴）。
    sim.run_refresh_pass(2000, active, ("transient", None))
    check("second transient: retry scheduled once more", sim.pending_retry_at == 2600)
    fired = sim.fire_due_retry(2600, ("transient", None), active)
    check("auto retry fails: fires once, preserves previous archived rows",
          fired is True and sim.auto_retry_failures == 1
          and [r["id"] for r in sim.archived] == ["a1", "a2", "a3"])
    check("auto retry fails with data: still no notice, no re-schedule",
          sim.notice is None and sim.pending_retry_at is None)
    check("auto retry fails: no second retry storm (fire again is a no-op)",
          sim.fire_due_retry(5000, ("ok", [A1]), active) is False
          and sim.auto_retries == 2)

    # 5) 首次就失败（无任何归档数据）：保留原因供「已归档」区域展示，仍静默补取一次。
    fresh = ArchiveListSim()
    outcome = fresh.run_refresh_pass(0, active, ("transient", None))
    check("transient with no data: no rows, reason retained for archived area",
          fresh.archived == [] and fresh.notice == TRANSIENT_TEXT)
    check("transient with no data: outcome still success (main list undisturbed)",
          outcome == ("success", None))
    check("transient with no data: silent retry scheduled", fresh.pending_retry_at == 600)
    fresh.fire_due_retry(600, ("ok", [A1]), active)
    check("transient with no data: auto retry success clears reason",
          fresh.notice is None and [r["id"] for r in fresh.archived] == ["a1"])

    # 6) 权限不足：沿用既有明示口径——清空归档 + 原因 + partial；不自动重试。
    sim2 = ArchiveListSim()
    sim2.run_refresh_pass(0, active, ("ok", [A1, A2]))
    outcome = sim2.run_refresh_pass(1000, active, ("permissionDenied", None))
    check("permissionDenied: archived cleared, explicit reason kept",
          sim2.archived == [] and sim2.notice == permission_denied_archived_text())
    check("permissionDenied: no auto retry (pointless)",
          sim2.pending_retry_at is None)
    check("permissionDenied: outcome stays partial with explicit reason",
          outcome == ("partial", permission_denied_archived_text()))
    check("permissionDenied: main list rows are unaffected (not modelled empty)",
          len(active) == 2)
    # 之后成功 → 清原因。
    outcome = sim2.run_refresh_pass(2000, active, ("ok", [A1]))
    check("success after permissionDenied clears notice",
          sim2.notice is None and [r["id"] for r in sim2.archived] == ["a1"]
          and outcome == ("success", None))

    # 7) 工作区降级语义不变：workspaceFailure/degraded 仍 partial 且优先；归档正常不受影响。
    sim3 = ArchiveListSim()
    outcome = sim3.run_refresh_pass(0, active, ("ok", [A1]),
                                    workspace_failure="当前配对权限不足，缺少 workspace.read 权限。")
    check("workspace failure: partial preserved, workspace notice set, archived intact",
          outcome == ("partial", "当前配对权限不足，缺少 workspace.read 权限。")
          and sim3.workspace_notice == "当前配对权限不足，缺少 workspace.read 权限。"
          and [r["id"] for r in sim3.archived] == ["a1"])
    outcome = sim3.run_refresh_pass(1000, active, ("ok", [A1]), workspace_degraded=True)
    check("workspace degraded: partial + degraded notice unchanged",
          outcome == ("partial", WORKSPACE_DEGRADED_TEXT)
          and sim3.workspace_notice == WORKSPACE_DEGRADED_TEXT)
    # 工作区失败 + 归档瞬时失败：partial 用工作区原因（优先），归档仍静默补偿。
    sim4 = ArchiveListSim()
    sim4.archived = [A1]
    outcome = sim4.run_refresh_pass(0, active, ("transient", None), workspace_degraded=True)
    check("workspace degraded + archived transient: workspace partial wins, archived preserved + retry",
          outcome == ("partial", WORKSPACE_DEGRADED_TEXT)
          and [r["id"] for r in sim4.archived] == ["a1"]
          and sim4.notice is None and sim4.pending_retry_at == 600)

    # 8) 新权威刷新作废上一轮待触发补偿（避免与本次结果竞态 / 重复请求）。
    sim5 = ArchiveListSim()
    sim5.run_refresh_pass(0, active, ("transient", None))
    check("pending retry before new pass", sim5.pending_retry_at == 600)
    sim5.run_refresh_pass(100, active, ("ok", [A1]))
    check("new authoritative pass cancels pending retry",
          sim5.pending_retry_at is None
          and sim5.fire_due_retry(600, ("ok", [A2]), active) is False)

    # 9) 补偿/重试门控：loading/needsRepair/offline/无 client/in-flight 都不发请求。
    sim6 = ArchiveListSim()
    sim6.run_refresh_pass(0, active, ("transient", None))
    sim6.loading = True
    check("retry blocked while full load in progress",
          sim6.fire_due_retry(600, ("ok", [A1]), active) is False)
    sim6.loading = False
    sim6.needs_repair = True
    check("retry blocked when needsRepair",
          sim6.retry_archived_list(700, ("ok", [A1]), active) is False)
    sim6.needs_repair = False
    sim6.online = False
    check("retry blocked when offline",
          sim6.retry_archived_list(700, ("ok", [A1]), active) is False)
    sim6.online = True
    sim6.has_client = False
    check("retry blocked without client",
          sim6.retry_archived_list(700, ("ok", [A1]), active) is False)
    sim6.has_client = True
    sim6.in_flight = True
    check("retry blocked while another archived retry in flight",
          sim6.retry_archived_list(700, ("ok", [A1]), active) is False)

    # 10) 显式重试（归档区域「重试」）：成功清原因；无数据仍失败保留原因；有数据失败不提示。
    sim7 = ArchiveListSim()
    sim7.run_refresh_pass(0, active, ("transient", None))
    check("explicit retry allowed from archived notice state",
          sim7.pending_retry_at == 600)
    ok = sim7.retry_archived_list(200, ("transient", None), active)
    check("explicit retry fails with no data: notice stays, no auto re-schedule",
          ok is True and sim7.notice == TRANSIENT_TEXT and sim7.pending_retry_at is None)
    ok = sim7.retry_archived_list(300, ("ok", [A1]), active)
    check("explicit retry success: rows arrive and notice cleared",
          ok is True and [r["id"] for r in sim7.archived] == ["a1"] and sim7.notice is None)

    sim8 = ArchiveListSim()
    sim8.run_refresh_pass(0, active, ("ok", [A1, A2]))
    sim8.run_refresh_pass(1000, active, ("transient", None))
    ok = sim8.retry_archived_list(1100, ("transient", None), active)
    check("explicit retry fails with data: archive preserved and still no notice",
          ok is True and [r["id"] for r in sim8.archived] == ["a1", "a2"]
          and sim8.notice is None)

    # 11) 重新配对/凭据失效：待触发补偿作废。
    sim9 = ArchiveListSim()
    sim9.run_refresh_pass(0, active, ("transient", None))
    sim9.cancel_retry()
    check("markPaired/credential failure cancels pending archived retry",
          sim9.pending_retry_at is None
          and sim9.fire_due_retry(600, ("ok", [A1]), active) is False)

    # 12) 归档行与活跃行 id 冲突时以活跃为准（沿用既有过滤）。
    sim10 = ArchiveListSim()
    sim10.run_refresh_pass(0, [row("dup")], ("ok", [row("dup"), row("only-archived")]))
    check("archived rows exclude IDs present in active list",
          [r["id"] for r in sim10.archived] == ["only-archived"])


# --------------------------------------------------------------------------
# 3) 源码不变量
# --------------------------------------------------------------------------

def run_source_invariants():
    state = read("HarnessMobile/RemoteConnectionState.swift")
    root_list = read("HarnessMobile/Root/HMRootRemoteWorkspaceList.swift")
    write_actions = read("HarnessMobile/RemoteConnectionState+WriteActions.swift")

    # --- RemoteConnectionState：失败分类 ---
    check("state: transient failure uses dedicated text (not inline string)",
          'private static let archivedTransientFailureText = "归档列表暂不可用，请稍后重试。"' in state)
    check("state: permissionDenied flagged separately from transient",
          "var archivedPermissionDenied = false" in state
          and "archivedPermissionDenied = true" in state)
    check("state: archived permissionDenied keeps explicit message prefix",
          'archivedFailure = "归档列表暂不可用：\\(Self.permissionDeniedText(required: required, message: message))"' in state)
    check("state: both transient catch paths use archivedTransientFailureText",
          state.count("archivedFailure = Self.archivedTransientFailureText") >= 2)

    # --- 保留旧数据 + 不写全宽警告状态 ---
    check("state: transient failure keeps previous archivedSessions",
          "archivedDisplayRows = archivedSessions" in state)
    check("state: notice only when no usable archived data",
          "archivedDisplayNotice = archivedSessions.isEmpty ? archivedFailure : nil" in state)
    check("state: permissionDenied keeps explicit clear+reason",
          "archivedDisplayRows = []\n                    archivedDisplayNotice = archivedFailure" in state)
    check("state: success sets notice nil and rows from fresh fetch",
          "archivedDisplayRows = archivedRows\n                archivedDisplayNotice = nil" in state)
    check("state: combined groups rebuilt from displayed (possibly preserved) archived rows",
          "let combined = RemoteWorkspaceGroup.groups(sessions: rows + archivedDisplayRows, workspaceReply: workspacesReply)" in state
          and "combinedWorkspaceGroups = combined.groups" in state)
    check("state: success clears archivedGroupingNotice via assignment",
          "archivedGroupingNotice = archivedDisplayNotice" in state)
    check("state: no inline archived clear on failure assignment left",
          "archivedSessions = archivedRows\n            archivedGroupingNotice = archivedFailure" not in state)

    # --- outcome：瞬时失败不再 partial；权限不足保留 partial ---
    check("state: transient archived failure no longer returns partial",
          "if archivedPermissionDenied, let archivedFailure {" in state
          and "if let archivedFailure {\n                return .partial(archivedFailure)\n            }" not in state)
    check("state: workspace failure/degraded partial order preserved before archived",
          state.index("if let workspaceFailure {\n                return .partial(workspaceFailure)")
          < state.index("if archivedPermissionDenied, let archivedFailure {"))
    check("state: workspaceGroupingNotice semantics untouched",
          "workspaceGroupingNotice = workspaceFailure" in state
          and 'workspaceGroupingNotice = "工作区列表暂不可用，已按「未分组」显示会话。"' in state
          and "workspaceGroupingNotice = nil" in state)
    check("write actions: partial outcome handling unchanged (consumer intact)",
          "case .partial(let message):" in write_actions
          and "操作已在电脑端完成，但刷新远程列表不完整：" in write_actions)

    # --- 静默补偿一次 ---
    check("state: one silent archived retry scheduled only for transient failure",
          "if archivedFailure != nil, !archivedPermissionDenied {\n                scheduleArchivedRetryIfNeeded(fresh: fresh)\n            } else {\n                cancelArchivedRetry()\n            }" in state)
    check("state: retry delay 600ms, only archived endpoint, same fresh semantics",
          "try? await Task.sleep(for: .milliseconds(600))" in state
          and "let reply = try await client.listSessions(archived: true, fresh: archivedRetryFresh)" in state
          and "scheduleArchivedRetryIfNeeded(fresh: fresh)" in state
          and "archivedRetryFresh = true" in state
          and "archivedRetryFresh = fresh" in state)
    check("state: retry task has token + in-flight + fresh-generation guards",
          "private var archivedRetryTask: Task<Void, Never>?" in state
          and "private var archivedRetryToken = UUID()" in state
          and "guard archivedRetryToken == token, !archivedRetryInFlight, !isLoading, !needsRepair," in state
          and "sessionGeneration == generation" in state)
    retry_block = state[state.index("private func performArchivedRetry"):
                        state.index("/// 某项权限是否已知具备")]
    check("state: retry does not reschedule itself (single silent retry)",
          "scheduleArchivedRetryIfNeeded" not in retry_block
          and state.count("scheduleArchivedRetryIfNeeded(fresh: fresh)") == 1)
    check("state: new authoritative pass cancels pending/in-flight archived retry",
          "cancelArchivedRetry()\n        guard let client = self.client else {" in state)
    check("state: retry success clears notice and recomputes combined groups",
          "archivedSessions = archivedRows\n            archivedGroupingNotice = nil\n            combinedWorkspaceGroups = RemoteWorkspaceGroup.groups(sessions: sessions + archivedRows," in state)
    check("state: retry failure keeps data, notice only when empty",
          "if archivedSessions.isEmpty { archivedGroupingNotice = Self.archivedTransientFailureText }" in state)
    check("state: retry permissionDenied clears + explicit reason",
          "if case .permissionDenied(let required, let granted, let message) = hub {" in state
          and 'archivedGroupingNotice = "归档列表暂不可用：\\(Self.permissionDeniedText(required: required, message: message))"' in state)
    check("state: explicit retryArchivedList entry gated, only archived",
          "func retryArchivedList() async {" in state
          and "guard !isLoading, status == .online, !needsRepair, client != nil, !archivedRetryInFlight else { return }" in state)
    check("state: retry-in-flight published for archived area only",
          "@Published private(set) var isRetryingArchived = false" in state
          and "isRetryingArchived = true" in state
          and "isRetryingArchived = false" in state)
    check("state: retry cancelled on markPaired/credential failure/unrepairable",
          state.count("cancelArchivedRetry()") >= 6)
    check("state: retry uses latest service reply for combined grouping",
          "archivedRetryWorkspaceReply = workspacesReply" in state
          and "workspaceReply: archivedRetryWorkspaceReply).groups" in state)

    # --- Root 列表：全宽警告移除，仅归档区域提示 + 重试 ---
    notices_start = root_list.index("private func remoteArchivedNotices")
    notices_block = root_list[notices_start:notices_start + 700]
    check("root: remoteArchivedNotices no longer renders archivedGroupingNotice",
          "archivedGroupingNotice" not in notices_block.split("archivedActionError")[0])
    check("root: action error/success notices still rendered at top",
          "if let error = state.archivedActionError {" in notices_block
          and "if let success = state.archivedActionSuccess {" in notices_block)
    check("root: archived reason only inside onlyArchived empty state",
          "} else if archivedFilter == .onlyArchived {\n            if let notice = state.archivedGroupingNotice {" in root_list
          and "archivedUnavailableState(notice)" in root_list)
    check("root: archived area shows reason + retry calling retryArchivedList",
          "private func archivedUnavailableState(_ notice: String) -> some View {" in root_list
          and "Task { await state.retryArchivedList() }" in root_list
          and 'Text("重试")' in root_list)
    check("root: archived retry shows in-progress state",
          "if state.isRetryingArchived {" in root_list
          and 'Text("正在重试…")' in root_list
          and "ProgressView().controlSize(.small)" in root_list)
    check("root: empty archived state fallback text unchanged",
          'Text(normalizedQuery.isEmpty ? "暂无已归档会话" : "没有匹配的已归档会话")' in root_list)
    check("root: archivedGroupingNotice referenced exactly once (archived area only)",
          root_list.count("archivedGroupingNotice") == 1)

    # --- 行数上限 ---
    for rel in ("HarnessMobile/RemoteConnectionState.swift",
                "HarnessMobile/Root/HMRootRemoteWorkspaceList.swift"):
        count = len(read(rel).splitlines())
        check(f"line limit <=1200: {rel.split('/')[-1]} ({count})", count <= 1200)


def main():
    run_scenarios()
    run_source_invariants()
    print(f"--- {checks} checks, {len(failures)} failures ---")
    if failures:
        for failure in failures:
            print(f"FAILED: {failure}")
        raise SystemExit(1)
    print("ALL ARCHIVED LIST RESILIENCE REPLAY CHECKS PASSED")


if __name__ == "__main__":
    main()
