#!/usr/bin/env python3
"""build 135 根页运行环实时同步回放：live 运行覆盖镜像 + 根页行状态合并 + Swift 接线源码不变量。

现场 bug：根页远程列表行 `running` 只来自 `state.load` 的列表快照（`RemoteSessionRow.running`），
生成中根页没有运行环、下拉刷新后才出现；聊天页却用实时 `store.isSending`。

修复口径（与 Swift 同口径镜像）：
- `RemoteConnectionState.liveRunningSessionIDs`（@Published）：聊天页 `store.isSending` → 根页 live 覆盖；
- 行状态 = 列表快照 `row.running` || `state.isLiveRunning(row.id)`（归档/作废一致）；
- 离开会话时仍在跑则保留 live 覆盖，由权威列表刷新 `reconcileLiveRunningAfterAuthoritativeLoad`
  裁剪为「权威 running=true」；重新配对/凭据失效清空；
- 根页重新露出（抽屉打开）做一次 `refreshListQuietly`（不切 connecting、不覆盖错误、串行队列）；
- 对照本机 `LocalSidebarPage` 的 `row.running || (row.id == chat.currentSessionID && chat.isSending)` 兜底。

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
# 1) live 运行覆盖镜像（RemoteConnectionState）
# --------------------------------------------------------------------------

class LiveRunningMirror:
    def __init__(self):
        self.ids = set()
        self.publishes = 0

    def set_live_running(self, running, session_id):
        """镜像 setLiveRunning(_:sessionID:)：空 id 忽略；仅值变化才发布。"""
        if not session_id:
            return
        before = set(self.ids)
        if running:
            self.ids.add(session_id)
        else:
            self.ids.discard(session_id)
        if self.ids != before:
            self.publishes += 1

    def is_live_running(self, session_id):
        return session_id in self.ids

    def reconcile(self, rows):
        """镜像 reconcileLiveRunningAfterAuthoritativeLoad(_:)：只保留权威 running=true 的会话。"""
        if not self.ids:
            return
        running_ids = {row["id"] for row in rows if row.get("running")}
        nxt = self.ids & running_ids
        if nxt != self.ids:
            self.ids = nxt
            self.publishes += 1

    def clear_all(self):
        """镜像 markPaired/applyLocalCredentialFailure/applyUnrepairableCredentialFailure。"""
        if self.ids:
            self.ids = set()
            self.publishes += 1


# 2) 行状态镜像：HMRootRemoteWorkspaceList.remoteRow / remoteIsRunning
STATUS_PRIORITY = {"attention": 3, "running": 2, "unread": 1, "none": 0}


def resolve_status(*candidates):
    """镜像 HMDrawerStatus.resolved(_:)：attention > running > unread > none。"""
    return max(candidates, key=lambda c: STATUS_PRIORITY[c])


def remote_row_status(row, archived, live):
    if archived:
        return "none"
    return resolve_status(
        "none" if row.get("pendingInteraction") is None else "attention",
        "running" if (row.get("running") or live.is_live_running(row["id"])) else "none",
    )


def remote_is_running(row, live):
    """镜像 remoteIsRunning(_:)：快照 running 或 live 覆盖（运行环 + 归档运行中判定同口径）。"""
    return bool(row.get("running")) or live.is_live_running(row["id"])


def archive_needs_running_prompt(row, live):
    """镜像 handleRemoteAction(.archive) 的运行中判定：build 135 起用 remoteIsRunning。"""
    return remote_is_running(row, live)


def local_row_running(row, current_session_id, local_is_sending):
    """镜像 LocalSidebarPage 的本机兜底：row.running || (row.id == 当前 && chat.isSending)。"""
    return bool(row.get("running")) or (
        row["id"] == current_session_id and local_is_sending)


def quiet_refresh_allowed(is_loading, status, needs_repair, is_auto_selecting, has_client):
    """镜像 refreshListQuietly 门控。"""
    return (not is_loading and status == "online" and not needs_repair
            and not is_auto_selecting and has_client)


def row(sid, running=False, pending=None):
    return {"id": sid, "running": running, "pendingInteraction": pending}


# --------------------------------------------------------------------------
# 3) 场景断言
# --------------------------------------------------------------------------

def run_scenarios():
    live = LiveRunningMirror()

    # 1) 冷启动/列表快照 running=false：生成前无环。
    s1 = row("s1", running=False)
    check("snapshot idle: no ring, live empty", remote_row_status(s1, False, live) == "none")

    # 2) 聊天页开始生成：store.isSending true → live 覆盖 → 根页行立即有环（不等 state.load）。
    live.set_live_running(True, "s1")
    check("chat sending: live override turns ring on without list refresh",
          remote_row_status(s1, False, live) == "running")
    check("chat sending: archive running prompt also sees live running",
          archive_needs_running_prompt(s1, live) is True)
    check("chat sending: snapshot still stale running=false (proves live is the source)",
          s1["running"] is False)

    # 3) 重复上报 true 不重复发布（.task/.onAppear/.onReceive 可重复调用）。
    publishes = live.publishes
    for _ in range(3):
        live.set_live_running(True, "s1")
    check("idempotent true report does not republish", live.publishes == publishes)

    # 4) 生成结束：isSending true→false → 立刻清 live → 环消失（无需刷新）。
    live.set_live_running(False, "s1")
    check("sending ended: live cleared, ring off immediately",
          remote_row_status(s1, False, live) == "none" and not live.is_live_running("s1"))
    live.set_live_running(False, "s1")
    check("idempotent false report does not republish",
          live.publishes == publishes + 1)

    # 5) 离开会话时仍在跑：onDisappear 上报当前 isSending(true) → 保留 live → 根页有环。
    live.set_live_running(True, "s1")
    check("leave while running: live retained, root ring stays on",
          remote_row_status(s1, False, live) == "running")

    # 6) 权威刷新仍显示 running=true → reconcile 保留 live（不闪断）。
    live.reconcile([row("s1", running=True)])
    check("authoritative running=true keeps live override",
          live.is_live_running("s1") and remote_row_status(s1, False, live) == "running")

    # 7) 权威刷新显示已结束（running=false）→ reconcile 清 stale live → 环消失。
    publishes = live.publishes
    live.reconcile([row("s1", running=False)])
    check("authoritative running=false clears stale live override",
          not live.is_live_running("s1") and remote_row_status(s1, False, live) == "none")
    check("reconcile clearing publishes once", live.publishes == publishes + 1)

    # 8) 会话已归档/删除（不在活跃权威列表）→ stale live 清掉。
    live.set_live_running(True, "s1")
    live.reconcile([row("other", running=True)])
    check("archived/deleted session id removed by reconcile", not live.is_live_running("s1"))

    # 9) 多会话：只清 stale，保留仍被权威 running=true 的；另一会话 live 不被误清。
    live.set_live_running(True, "a")
    live.set_live_running(True, "b")
    live.set_live_running(True, "c")
    live.reconcile([row("a", running=True), row("b", running=False)])
    check("reconcile keeps running=true, drops running=false and missing",
          live.ids == {"a"})

    # 10) 空 id 忽略（不产生幽灵 live 项）。
    live2 = LiveRunningMirror()
    live2.set_live_running(True, "")
    check("empty session id ignored", live2.ids == set() and live2.publishes == 0)

    # 11) 重新配对/凭据失效清空 live（避免跨凭据残留运行环）。
    live2.set_live_running(True, "x")
    live2.clear_all()
    check("paired/reset clears live overrides", live2.ids == set())

    # 12) 行状态优先级：pendingInteraction attention 仍压过 running（含 live）。
    live3 = LiveRunningMirror()
    live3.set_live_running(True, "s1")
    check("attention outranks live running",
          remote_row_status(row("s1", running=False, pending="approval"), False, live3) == "attention")

    # 13) 归档行永不显示运行环（沿用既有口径 archived ? .none）。
    check("archived row never shows ring", remote_row_status(row("s1", running=True), True, live3) == "none")

    # 14) 归档运行中判定同口径：快照 running 或 live 覆盖都触发二次确认提示。
    check("archive running check uses snapshot running",
          archive_needs_running_prompt(row("s2", running=True), LiveRunningMirror()) is True)
    live4 = LiveRunningMirror()
    live4.set_live_running(True, "s3")
    check("archive running check uses live override",
          archive_needs_running_prompt(row("s3", running=False), live4) is True)
    check("archive idle session archives without prompt",
          archive_needs_running_prompt(row("s4", running=False), live4) is False)

    # 15) 本机兜底对照（同口径）：只有「当前会话 && chat.isSending」才由本机实时态补 running。
    check("local parity: current session sending shows ring",
          local_row_running(row("l1", running=False), "l1", True) is True)
    check("local parity: non-current session sending does not leak ring",
          local_row_running(row("l2", running=False), "l1", True) is False)
    check("local parity: snapshot running still shows ring",
          local_row_running(row("l2", running=True), "l1", False) is True)

    # 16) refreshListQuietly 门控：仅在线/非加载/非修复/非自动选线/有 client 才触发（避免与 load 冲突/风暴）。
    check("quiet refresh guard: online idle allowed",
          quiet_refresh_allowed(False, "online", False, False, True) is True)
    for kwargs, label in [
        (dict(is_loading=True, status="online", needs_repair=False, is_auto_selecting=False, has_client=True),
         "loading"),
        (dict(is_loading=False, status="connecting", needs_repair=False, is_auto_selecting=False, has_client=True),
         "connecting"),
        (dict(is_loading=False, status="online", needs_repair=True, is_auto_selecting=False, has_client=True),
         "needsRepair"),
        (dict(is_loading=False, status="online", needs_repair=False, is_auto_selecting=True, has_client=True),
         "autoSelecting"),
        (dict(is_loading=False, status="online", needs_repair=False, is_auto_selecting=False, has_client=False),
         "no client"),
    ]:
        check(f"quiet refresh guard blocks {label}", quiet_refresh_allowed(**kwargs) is False)


# --------------------------------------------------------------------------
# 4) 源码不变量
# --------------------------------------------------------------------------

def run_source_invariants():
    state = read("HarnessMobile/RemoteConnectionState.swift")
    chatview = read("HarnessMobile/RemoteChatView.swift")
    content = read("HarnessMobile/ContentView.swift")
    root_list = read("HarnessMobile/Root/HMRootRemoteWorkspaceList.swift")
    local = read("HarnessMobile/LocalSidebarPage.swift")
    root_content = read("HarnessMobile/Root/HMRootContent.swift")

    # --- RemoteConnectionState：live 覆盖 + reconcile + 清理点 + 轻量刷新 ---
    check("state: liveRunningSessionIDs is @Published",
          "@Published internal(set) var liveRunningSessionIDs: Set<String> = []" in state)
    check("state: setLiveRunning publishes only on change",
          "func setLiveRunning(_ running: Bool, sessionID: String) {" in state
          and "guard !sessionID.isEmpty else { return }" in state
          and "if !liveRunningSessionIDs.contains(sessionID) { liveRunningSessionIDs.insert(sessionID) }" in state
          and "} else if liveRunningSessionIDs.contains(sessionID) {" in state)
    check("state: isLiveRunning lookup",
          "func isLiveRunning(_ sessionID: String) -> Bool {" in state
          and "liveRunningSessionIDs.contains(sessionID)" in state)
    check("state: reconcile intersects with authoritative running rows",
          "private func reconcileLiveRunningAfterAuthoritativeLoad(_ rows: [RemoteSessionRow]) {" in state
          and "let runningIDs = Set(rows.filter(\\.running).map(\\.id))" in state
          and "let next = liveRunningSessionIDs.intersection(runningIDs)" in state)
    check("state: reconcile called right after sessions assignment in runRefreshPass",
          state.index("sessions = rows") < state.index("reconcileLiveRunningAfterAuthoritativeLoad(rows)")
          and "reconcileLiveRunningAfterAuthoritativeLoad(rows)" in state)
    check("state: live cleared on markPaired + credential failure + unrepairable",
          state.count("liveRunningSessionIDs = []") >= 3
          and "@Published internal(set) var liveRunningSessionIDs: Set<String> = []" in state)
    check("state: refreshListQuietly guard + serial queue writeRefresh, no connecting",
          "func refreshListQuietly(profile: ConnectionProfile) async {" in state
          and "guard !isLoading, status == .online, !needsRepair, !isAutoSelecting, client != nil else { return }" in state
          and "validity: .write(sessionGeneration)," in state
          and "mode: .writeRefresh)" in state)
    quiet_start = state.index("func refreshListQuietly")
    quiet_body = state[quiet_start:quiet_start + 600]
    check("state: quiet refresh does not call load()/set connecting",
          "state.load(" not in quiet_body and "status = .connecting" not in quiet_body
          and "errorMessage =" not in quiet_body)

    # --- RemoteChatView：上报 live 运行态 ---
    check("chatview: onRunningChange property with default nil",
          "var onRunningChange: ((Bool) -> Void)? = nil" in chatview)
    check("chatview: init accepts onRunningChange default nil and stores it",
          "onRunningChange: ((Bool) -> Void)? = nil) {" in chatview
          and "self.onRunningChange = onRunningChange" in chatview)
    check("chatview: reports after first load/start streaming (task)",
          "onRunningChange?(store.isSending)" in chatview)
    check("chatview: reports every isSending change",
          "onRunningChange?(newValue)" in chatview)
    check("chatview: reports on state publisher re-align",
          "self.onRunningChange?(self.store.isSending)" in chatview)
    check("chatview: onAppear reports only when store ready (no false-clear flicker)",
          "if store.isReady { onRunningChange?(store.isSending) }" in chatview)
    disappear_block = chatview[chatview.index(".onDisappear {"):]
    check("chatview: onDisappear reports isSending before stopping/cancelling store",
          "onRunningChange?(store.isSending)" in disappear_block
          and disappear_block.index("onRunningChange?(store.isSending)")
          < disappear_block.index("store.stopStreaming()")
          and disappear_block.index("onRunningChange?(store.isSending)")
          > disappear_block.index("cancelRemotePermissionRecovery()"))
    check("chatview: onDisappear keeps live when still sending (comment documents retention)",
          "离开时以 store.isSending 最新值同步" in chatview
          and "仍在生成则保留 running（远程还在跑），已结束则清掉" in chatview)
    check("chatview: sending change still drives existing handler first",
          "handleRemoteSendingChange(from: oldValue, to: newValue)" in chatview)

    # --- ContentView：注入回调 + 抽屉打开静默刷新 ---
    check("content: RemoteChatView call passes onRunningChange",
          "onRunningChange: { running in" in content
          and "registry.state(for: profile.id).setLiveRunning(running, sessionID: sessionID)" in content)
    check("content: exactly one onRunningChange injection",
          content.count("onRunningChange: { running in") == 1)
    check("content: drawer open triggers scheduleRootQuietRefresh",
          ".onChange(of: drawerPresented) { _, open in" in content
          and "scheduleRootQuietRefresh()" in content)
    check("content: drawer close invalidates pending quiet refresh token",
          "rootQuietRefreshToken &+= 1" in content)
    check("content: quiet refresh token + delayed + guards drawer/source",
          "private func scheduleRootQuietRefresh()" in content
          and "try? await Task.sleep(for: .milliseconds(360))" in content
          and "token == rootQuietRefreshToken, drawerPresented," in content
          and "case .remote(let profileID) = selectedSource," in content)
    check("content: quiet refresh calls state.refreshListQuietly (not state.load)",
          "await registry.state(for: profileID).refreshListQuietly(profile: profile)" in content)
    check("content: foreground refresh unchanged (state.load via loadAndProbe remains)",
          "await loadAndProbe(profile: profile)" in content
          and "private func refreshSelectedRemoteAfterForeground() async {" in content)
    # 根页 Sheet（新建工作区/网络线路）监听同一 state：开合期间停 2s /health 探测，避免探测样本触发 sheet 整页重算。
    presence_block = content[content.index("private func handleRootSheetPresenceChange"):
                             content.index("private func handleRootSheetDismissed")]
    check("content: root sheet presence stops health probe in both directions",
          "stopHealthProbe()" in presence_block
          and presence_block.index("stopHealthProbe()")
          < presence_block.index("taskNotifications.updateVisibleDestination(nil)"))
    dismissed_block = content[content.index("private func handleRootSheetDismissed"):
                              content.index("@ViewBuilder\n    private var baseSessionPage")]
    check("content: sheet dismissed restarts health probe + auto-select handoff intact",
          "startHealthProbeIfNeeded(source: selectedSource, phase: scenePhase)" in dismissed_block
          and "autoSelectHandled(profileID: linesProfileID)" in dismissed_block)

    # --- HMRootRemoteWorkspaceList：行/归档判定合并 live ---
    check("root list: remoteIsRunning merges snapshot + live",
          "private func remoteIsRunning(_ row: RemoteSessionRow) -> Bool {" in root_list
          and "row.running || state.isLiveRunning(row.id)" in root_list)
    check("root list: row status uses merged running",
          "let running = remoteIsRunning(row)" in root_list
          and "running ? .running : .none" in root_list)
    check("root list: no direct snapshot-only row.running status left",
          "row.running ? .running : .none" not in root_list)
    check("root list: archive running prompt uses merged running",
          "if remoteIsRunning(row) {" in root_list
          and "if row.running {" not in root_list)
    check("root list: archived rows still forced .none",
          "let status: HMDrawerStatus = archived ? .none : HMDrawerStatus.resolved(" in root_list)

    # --- 本机兜底对照（read-only reference） ---
    check("local sidebar parity: row.running || (current && chat.isSending) present",
          "row.running || (row.id == chat.currentSessionID && chat.isSending)" in local)
    check("local sidebar loads are not touched by this change (no live state usage)",
          "isLiveRunning" not in local)

    # --- HMRootContent：根页只读 refreshable 仍走 state.load（显式刷新） ---
    check("root content: pull-to-refresh still authoritative state.load",
          "await state.load(profile: profile)" in root_content)

    # --- 行数上限 ---
    for rel in ("HarnessMobile/RemoteConnectionState.swift",
                "HarnessMobile/RemoteChatView.swift",
                "HarnessMobile/ContentView.swift",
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
    print("ALL SESSION RUNNING SYNC REPLAY CHECKS PASSED")


if __name__ == "__main__":
    main()
