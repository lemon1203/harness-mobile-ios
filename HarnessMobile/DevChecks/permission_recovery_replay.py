#!/usr/bin/env python3
"""build 135 权限冷启动恢复回放：退避/门控策略镜像 + RemoteChatView 状态机镜像 + Swift 接线源码不变量。

纯逻辑镜像：
- `RemoteConversationStore+PermissionRecovery.swift` 的 `RemotePermissionRecoveryPolicy`
  （gateRetryDelaysMilliseconds / nextGateRetryDelayMilliseconds /
  shouldLoadAfterStateChange / shouldScheduleGateRetry）；
- `RemoteChatView.swift` 的权限恢复状态机（requestRemotePermissionLoad /
  handleRemotePermissionGateBlocked / scheduleRemotePermissionRetryIfNeeded /
  handleRemotePermissionStateChange / handleRemotePermissionSendingChange /
  handleRemotePermissionPanelOpened / clearRemotePermissionRetryState）。

现场 bug：点 Bark 通知深链冷启动进会话时，首次 `loadRemotePermissionIfNeeded()` 在
`remotePermissionGate?() != nil` 处静默 return（进入瞬间连接态未 online/loading），
之后状态恢复也不重试；诊断日志没有任何 permission 行；面板空态显示误导死文本。
本回放锁定：门控阻塞必须写诊断 + 真实原因、按 0.5/1.5/3s 退避重试、状态恢复/生成结束/
打开面板补试、成功后停、失败不刷屏；轮询窗口延长；面板加载态/真实原因文案。

不编译 Swift，仅 Python 镜像 + 源码级不变量。
"""

from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "HarnessMobile"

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
# 1) 策略镜像（与 Swift RemotePermissionRecoveryPolicy 同口径）
# --------------------------------------------------------------------------

GATE_RETRY_DELAYS_MS = [500, 1500, 3000]
# 成功读取的默认档位（与 RemotePermissionSupport 解析出的 PermissionOption 形状一致；回放只用非空判断）。
DEFAULT_OPTIONS = [{"value": "read-only", "name": "只读"}]


def next_gate_retry_delay_ms(retries_used):
    if retries_used < 0 or retries_used >= len(GATE_RETRY_DELAYS_MS):
        return None
    return GATE_RETRY_DELAYS_MS[retries_used]


def should_load_after_state_change(options_empty, load_in_flight, busy,
                                   gate_blocked_now, previously_gate_blocked):
    if not (options_empty and not load_in_flight and not busy and not gate_blocked_now):
        return False
    return bool(previously_gate_blocked)


def should_schedule_gate_retry(options_empty, load_in_flight, busy,
                               already_pending, retries_used):
    if not (options_empty and not load_in_flight and not busy and not already_pending):
        return False
    return next_gate_retry_delay_ms(retries_used) is not None


# --------------------------------------------------------------------------
# 2) RemoteChatView 权限恢复状态机镜像（单线程 + 显式时钟；与 Swift 方法逐条对应）
# --------------------------------------------------------------------------

class RecoverySim:
    """镜像 build 135 RemoteChatView 的权限恢复逻辑。

    gate()        -> str | None   门控原因（online/!isLoading/!needsRepair/input/归档）
    fail()        -> str | None   门控放行后 /permission 读取的真实失败文案（store 写入 loadError）
    options       -> 读取成功返回的档位列表
    auto_gate     -> 模拟「发起后门控短暂翻转」（autoSelect 的 load 置 isLoading）
    """

    def __init__(self, gate=None, fail=None, options=None, busy=False, auto_gate=None):
        self.gate = gate or (lambda: None)
        self.fail = fail or (lambda: None)
        self.options_result = list(DEFAULT_OPTIONS if options is None else options)
        self.busy = busy
        self.auto_gate = auto_gate or (lambda: None)
        self.options = []
        self.load_error_text = None
        self.diagnostics = []
        self.loads = []
        self.in_flight = False
        self.attempts = 0
        self.gate_blocked = False
        self.gate_reason = None
        self.retry_index = 0
        self.retry_pending = False
        self.retry_exhausted = False
        self.pending_retry = None   # (fire_at_ms, retry_number)
        self.scheduled = []         # (delay_ms, retry_number)
        self.skipped_records = 0
        self.exhausted_records = 0

    # ---- store 侧（RemoteConversationStore+PermissionRecovery.swift） ----

    def _store_load(self, trigger, attempt):
        blocked = self.gate()
        if blocked:
            # ModelsPermissions.loadRemotePermission 的门控分支：只写 loadError，不记诊断（旧行为）
            self.load_error_text = blocked
            return
        if self.busy:
            self.diagnostics.append(
                f"permission load skipped trigger={trigger} attempt={attempt} reason=busy")
            return
        self.diagnostics.append(
            f"permission load start trigger={trigger} attempt={attempt}")
        error = self.fail()
        if error is not None:
            self.load_error_text = error
            self.diagnostics.append("permission load failed")
            return
        self.options = list(self.options_result)
        self.load_error_text = None
        self.diagnostics.append(f"permission loaded options={len(self.options)}")

    def _load_with_diagnostics(self, trigger, attempt):
        blocked = self.gate()
        if blocked:
            self.record_skipped(blocked, trigger)
            return
        if self.busy:
            self.diagnostics.append(
                f"permission load skipped trigger={trigger} attempt={attempt} reason=busy")
            return
        self.diagnostics.append(
            f"permission load start trigger={trigger} attempt={attempt}")
        self._store_load(trigger, attempt)
        if self.options:
            return
        # 发起后门控短暂翻转（autoSelect load 置 isLoading）：store 静默返回，这里补真实原因。
        blocked_after = self.gate()
        if blocked_after:
            self.record_skipped(blocked_after, trigger)
            return
        reason = self.load_error_text or "unknown"
        self.diagnostics.append(
            f"permission load empty trigger={trigger} attempt={attempt} reason={reason}")

    def record_skipped(self, reason, trigger):
        self.load_error_text = reason
        self.skipped_records += 1
        self.diagnostics.append(f"permission load skipped trigger={trigger} reason={reason}")

    # ---- RemoteChatView 侧 ----

    def request(self, trigger, force=False, now=0):
        if self.options:
            self.clear()
            return
        if self.in_flight or self.busy:
            return
        blocked = self.gate()
        if blocked:
            self._gate_blocked(blocked, trigger, force, now)
            return
        self.gate_blocked = False
        self.gate_reason = None
        self._cancel_retry()
        self.attempts += 1
        attempt = self.attempts
        self.in_flight = True
        self.loads.append((trigger, attempt))
        self._load_with_diagnostics(trigger, attempt)
        self.in_flight = False
        if self.options:
            self.clear()
            return
        # 发起后门控被短暂挡住（如 autoSelect 的 load 置 isLoading）：按 gate blocked 记录并退避。
        blocked_after = self.gate()
        if blocked_after:
            self._gate_blocked(blocked_after, trigger, True, now)

    def _gate_blocked(self, reason, trigger, force, now):
        changed = self.gate_reason != reason
        if force or changed or not self.gate_blocked:
            self.record_skipped(reason, trigger)
        self.gate_blocked = True
        self.gate_reason = reason
        self._schedule(now)

    def _schedule(self, now):
        options_empty = not self.options
        if not should_schedule_gate_retry(options_empty, self.in_flight, self.busy,
                                          self.retry_pending, self.retry_index):
            if (options_empty and not self.in_flight and not self.busy
                    and not self.retry_pending
                    and next_gate_retry_delay_ms(self.retry_index) is None
                    and not self.retry_exhausted):
                self.retry_exhausted = True
                self.exhausted_records += 1
                self.diagnostics.append(
                    f"permission retry exhausted retries={self.retry_index}")
            return
        delay = next_gate_retry_delay_ms(self.retry_index)
        self.retry_index += 1
        number = self.retry_index
        self.retry_pending = True
        self.pending_retry = (now + delay, number)
        self.scheduled.append((delay, number))
        self.diagnostics.append(
            f"permission retry scheduled retry={number} delay={delay}ms")

    def _cancel_retry(self):
        self.pending_retry = None
        self.retry_pending = False

    def clear(self):
        self._cancel_retry()
        self.retry_index = 0
        self.retry_exhausted = False
        self.gate_blocked = False
        self.gate_reason = None

    def handle_state_change(self, now=0):
        if self.options:
            return
        if self.in_flight or self.busy:
            return
        blocked = self.gate()
        if blocked:
            self._gate_blocked(blocked, "state", False, now)
            return
        if not should_load_after_state_change(True, self.in_flight, self.busy,
                                              False, self.gate_blocked):
            return
        self.request("state-online", now=now)

    def handle_sending_ended(self, now=0):
        self.request("sending-ended", force=True, now=now)

    def handle_panel_opened(self, now=0):
        self.request("panel-opened", force=True, now=now)

    def fire_due(self, now):
        """时钟推进：若待触发退避已到期则执行（镜像 permissionRetryTask 的 sleep 后回调）。"""
        if self.pending_retry is None:
            return False
        fire_at, number = self.pending_retry
        if now < fire_at:
            return False
        self.pending_retry = None
        self.retry_pending = False
        self.request(f"retry-{number}", force=True, now=now)
        return True


# --------------------------------------------------------------------------
# 3) 场景断言
# --------------------------------------------------------------------------

def run_scenarios():
    # 策略真值表：退避序列与边界。
    check("policy: delays are 0.5s/1.5s/3s",
          GATE_RETRY_DELAYS_MS == [500, 1500, 3000])
    check("policy: next delay walks 500/1500/3000 then nil",
          [next_gate_retry_delay_ms(i) for i in range(5)]
          == [500, 1500, 3000, None, None])
    check("policy: negative retries treated as exhausted", next_gate_retry_delay_ms(-1) is None)
    # 状态恢复只在「此前确实被 gate 挡住 + 当前放行 + 空/非在途/非忙」时加载。
    for options_empty in (False, True):
        for in_flight in (False, True):
            for busy in (False, True):
                for blocked_now in (False, True):
                    for was_blocked in (False, True):
                        expected = (options_empty and not in_flight and not busy
                                    and not blocked_now and was_blocked)
                        got = should_load_after_state_change(
                            options_empty, in_flight, busy, blocked_now, was_blocked)
                        if got != expected:
                            check("policy: shouldLoadAfterStateChange truth table", False)
                            break
                    else:
                        continue
                    break
                else:
                    continue
                break
            else:
                continue
            break
        else:
            continue
        break
    else:
        check("policy: shouldLoadAfterStateChange truth table (32 combos)", True)
    for options_empty in (False, True):
        for in_flight in (False, True):
            for busy in (False, True):
                for pending in (False, True):
                    for used in (-1, 0, 1, 2, 3, 4):
                        expected = (options_empty and not in_flight and not busy
                                    and not pending
                                    and next_gate_retry_delay_ms(used) is not None)
                        if should_schedule_gate_retry(
                                options_empty, in_flight, busy, pending, used) != expected:
                            check("policy: shouldScheduleGateRetry truth table", False)
                            break
                    else:
                        continue
                    break
                else:
                    continue
                break
            else:
                continue
            break
        else:
            continue
        break
    else:
        check("policy: shouldScheduleGateRetry truth table (96 combos)", True)
    check("policy: health-probe-only state change never re-fires a real failure",
          should_load_after_state_change(True, False, False, False, False) is False)

    # 场景 1：冷启动 gate 一直阻塞 → 不静默、按 500/1500/3000 退避，用尽后只记一次 exhaustion。
    sim = RecoverySim(gate=lambda: "远程电脑当前离线或需重新配对，无法切换远程会话权限。")
    sim.request("initial", now=0)
    check("gate-blocked initial: records skipped diagnostic + real reason",
          sim.skipped_records == 1 and sim.loads == []
          and sim.load_error_text == "远程电脑当前离线或需重新配对，无法切换远程会话权限。")
    check("gate-blocked initial: schedules first retry in 500ms",
          sim.scheduled == [(500, 1)] and sim.pending_retry == (500, 1))
    check("gate-blocked initial: no silent return (diagnostic mentions skipped + trigger=initial)",
          any("permission load skipped trigger=initial" in d for d in sim.diagnostics))
    check("gate-blocked initial: diagnostic reason carries real gate text",
          any("permission load skipped trigger=initial reason=远程电脑当前离线" in d
              for d in sim.diagnostics))
    # 同原因重复状态抖动不刷屏。
    for t in (10, 20, 30):
        sim.handle_state_change(now=t)
    check("gate-blocked: repeated same-reason state changes do not duplicate skip diagnostics",
          sim.skipped_records == 1 and sim.scheduled == [(500, 1)])
    check("gate-blocked: retry not due before 500ms", sim.fire_due(499) is False)
    check("gate-blocked: retry fires at 500ms", sim.fire_due(500) is True)
    check("gate-blocked: retry-1 also blocked, next retry in 1500ms",
          sim.scheduled == [(500, 1), (1500, 2)] and sim.pending_retry == (2000, 2)
          and sim.skipped_records == 2 and sim.loads == [])
    check("gate-blocked: retry-2 fires at 2000ms", sim.fire_due(2000) is True)
    check("gate-blocked: retry-2 schedules third retry in 3000ms",
          sim.scheduled == [(500, 1), (1500, 2), (3000, 3)]
          and sim.pending_retry == (5000, 3) and sim.skipped_records == 3)
    check("gate-blocked: retry-3 fires at 5000ms", sim.fire_due(5000) is True)
    check("gate-blocked: retry-3 exhausts backoff with one diagnostic",
          sim.retry_exhausted is True and sim.exhausted_records == 1
          and sim.pending_retry is None and sim.skipped_records == 4)
    check("gate-blocked: exhausted diagnostic records retry count",
          "permission retry exhausted retries=3" in sim.diagnostics)
    check("gate-blocked: no 4th retry scheduled / no further skip spam",
          sim.handle_state_change(now=6000) is None
          and sim.scheduled == [(500, 1), (1500, 2), (3000, 3)]
          and sim.exhausted_records == 1 and sim.pending_retry is None)

    # 场景 2：gate 阻塞后退避到期前状态恢复放行 → 立即加载并取消待触发退避（成功后停）。
    sim2 = RecoverySim(gate=lambda: "远程电脑当前离线或需重新配对，无法切换远程会话权限。")
    sim2.request("initial", now=0)
    sim2.gate = lambda: None
    sim2.handle_state_change(now=100)
    check("gate clears before backoff: state change triggers immediate load",
          sim2.loads == [("state-online", 1)] and sim2.pending_retry is None)
    check("gate clears: loaded options clear retry state",
          sim2.options and sim2.retry_index == 0 and sim2.gate_blocked is False
          and sim2.retry_exhausted is False)
    check("gate clears: pending retry never fires afterwards",
          sim2.fire_due(500) is False and len(sim2.loads) == 1)
    check("gate clears: diagnostics show start then loaded",
          any(d.startswith("permission load start trigger=state-online attempt=1")
              for d in sim2.diagnostics)
          and any(d.startswith("permission loaded options=") for d in sim2.diagnostics))

    # 场景 3：gate 阻塞后退避到期时 gate 已放行（无状态发布也能恢复）。
    sim3 = RecoverySim(gate=lambda: "blocked")
    sim3.request("initial", now=0)
    sim3.gate = lambda: None
    check("backoff retry self-heals when gate clears without state publish",
          sim3.fire_due(500) is True and sim3.loads == [("retry-1", 1)]
          and sim3.options and sim3.retry_index == 0)

    # 场景 4：门控已放行但 /permission 真失败 → 不自动重发；打开面板/生成结束按需重试。
    sim4 = RecoverySim(fail=lambda: "读取远程权限失败：HTTP 500")
    sim4.request("initial", now=0)
    check("real failure: load starts, no gate skip, no backoff scheduled",
          sim4.loads == [("initial", 1)] and sim4.scheduled == []
          and sim4.skipped_records == 0 and sim4.pending_retry is None)
    check("real failure: diagnostic records empty with real reason",
          any(d.startswith("permission load empty trigger=initial attempt=1 reason=读取远程权限失败")
              for d in sim4.diagnostics))
    check("real failure: loadErrorText carries store error for the panel",
          sim4.load_error_text == "读取远程权限失败：HTTP 500")
    sim4.handle_state_change(now=30000)
    check("real failure: unrelated state change (health probe) does not reload",
          len(sim4.loads) == 1)
    sim4.handle_panel_opened(now=40000)
    check("real failure: opening permission panel retries once", len(sim4.loads) == 2)
    sim4.handle_sending_ended(now=50000)
    check("real failure: sending true->false retries again", len(sim4.loads) == 3)

    # 场景 5：生成中发送结束补偿（冷启动期间 gate 被 isLoading 挡住，结束后补试成功）。
    sim5 = RecoverySim(gate=lambda: "远程电脑当前离线或需重新配对，无法切换远程会话权限。")
    sim5.request("initial", now=0)
    sim5.gate = lambda: None
    sim5.handle_sending_ended(now=50)
    check("sending-ended: force retry loads once gate clears",
          sim5.loads == [("sending-ended", 1)] and len(sim5.options) > 0)
    check("sending-ended: clears pending backoff", sim5.pending_retry is None)

    # 场景 6：发起后门控短暂翻转（autoSelect 的 load 置 isLoading）→ 不静默，记原因并重新退避。
    state = {"blocked": False}

    def flipping_gate():
        return "远程电脑当前离线或需重新配对，无法切换远程会话权限。" if state["blocked"] else None

    sim6 = RecoverySim(gate=flipping_gate)

    def flip_store_load(trigger, attempt):
        # autoSelect 的 load 在 /permission 真正检查门控前把状态置为 isLoading → store 静默返回空。
        state["blocked"] = True
        sim6.load_error_text = flipping_gate()

    sim6._store_load = flip_store_load
    sim6.request("initial", now=0)
    check("gate flips during load: wrapper records real skip reason (not silent)",
          sim6.skipped_records >= 1 and sim6.options == []
          and sim6.load_error_text == "远程电脑当前离线或需重新配对，无法切换远程会话权限。")
    check("gate flips during load: diagnostic carries skipped + real reason",
          any("permission load skipped trigger=initial" in d for d in sim6.diagnostics))
    check("gate flips during load: schedules backoff again",
          sim6.scheduled == [(500, 1)] and sim6.pending_retry == (500, 1))

    # 场景 7：options 已加载 → 初始/状态/面板/生成结束都不再发命令。
    sim7 = RecoverySim(options=[{"value": "read-only", "name": "只读"}])
    sim7.request("initial", now=0)
    sim7.handle_state_change(now=10)
    sim7.handle_panel_opened(now=20)
    sim7.handle_sending_ended(now=30)
    check("options loaded: every trigger is a no-op",
          len(sim7.loads) == 1 and sim7.scheduled == [] and sim7.skipped_records == 0)

    # 场景 8：切换权限在途（remotePermissionBusy）→ 不并发加载；面板打开也等忙结束。
    busy = {"value": True}
    sim8 = RecoverySim(gate=lambda: None, busy=True)
    sim8.request("initial", now=0)
    sim8.handle_panel_opened(now=10)
    check("busy: load request skipped while set-permission in flight",
          sim8.loads == [] and sim8.scheduled == [])
    busy["value"] = False
    sim8.busy = False
    sim8.request("initial", now=20)
    check("busy clears: next trigger loads", sim8.loads == [("initial", 1)])

    # 场景 9：初始 gate 阻塞 + 面板打开 → 立刻把真实原因写给面板（无需等退避）。
    sim9 = RecoverySim(gate=lambda: "已归档会话需先取消归档后再切换权限。")
    sim9.request("initial", now=0)
    sim9.handle_panel_opened(now=50)
    check("panel opened while gate blocked: real reason visible immediately",
          sim9.load_error_text == "已归档会话需先取消归档后再切换权限。"
          and sim9.skipped_records == 2)
    check("panel opened while blocked: existing pending retry not duplicated",
          sim9.scheduled == [(500, 1)] and sim9.pending_retry == (500, 1))
    check("panel opened while blocked: no /permission command sent",
          sim9.loads == [])

    # 场景 10：退避用尽后打开面板/状态恢复仍可强制重试（显式触发点不依赖退避计数）。
    sim10 = RecoverySim(gate=lambda: "blocked-reason")
    sim10.request("initial", now=0)
    sim10.fire_due(500)
    sim10.fire_due(2000)
    sim10.fire_due(5000)
    check("exhausted: explicit panel trigger still retries when gate allows",
          sim10.retry_exhausted is True)
    sim10.gate = lambda: None
    sim10.handle_panel_opened(now=6000)
    check("exhausted: panel-opened loads after gate clears",
          sim10.loads == [("panel-opened", 1)] and sim10.options)


# --------------------------------------------------------------------------
# 4) 源码不变量
# --------------------------------------------------------------------------

def run_source_invariants():
    chatview = read("HarnessMobile/RemoteChatView.swift")
    recovery = read("HarnessMobile/RemoteConversationStore+PermissionRecovery.swift")
    support = read("HarnessMobile/RemotePermissionSupport.swift")
    picker = read("HarnessMobile/PermissionPickerView.swift")
    chat = read("HarnessMobile/ChatView.swift")
    composer = read("HarnessMobile/ChatView+Composer.swift")
    models = read("HarnessMobile/RemoteConversationStore+ModelsPermissions.swift")

    # --- 旧 bug 形态不得回归 ---
    check("RemoteChatView: silent gate guard removed",
          "guard store.remotePermissionGate?() == nil else { return }" not in chatview)
    check("RemoteChatView: loadRemotePermissionIfNeeded removed",
          "loadRemotePermissionIfNeeded" not in chatview)
    check("RemoteChatView: no direct store.loadRemotePermission() call (goes through diagnostics wrapper)",
          "await store.loadRemotePermission()" not in chatview)

    # --- 入口与触发点 ---
    check("RemoteChatView: .task initial trigger after first load",
          'requestRemotePermissionLoad(trigger: "initial")' in chatview)
    check("RemoteChatView: initial trigger gated by didAttemptInitialPermissionLoad once",
          "if !didAttemptInitialPermissionLoad {" in chatview
          and 'requestRemotePermissionLoad(trigger: "initial")' in chatview)
    check("RemoteChatView: isSending onChange drives permission retry",
          "handleRemotePermissionSendingChange(from: oldValue, to: newValue)" in chatview)
    check("RemoteChatView: options-arrived onChange clears retry state",
          ".onChange(of: store.remotePermissionOptions.isEmpty)" in chatview
          and "if !isEmpty { clearRemotePermissionRetryState() }" in chatview)
    check("RemoteChatView: state publisher calls gate-aware handler",
          "self.handleRemotePermissionStateChange()" in chatview)
    check("RemoteChatView: info sheet open forces retry",
          'requestRemotePermissionLoad(trigger: "info-sheet", force: true)' in chatview)
    check("RemoteChatView: panel opened callback forces retry",
          "private func handleRemotePermissionPanelOpened()" in chatview
          and 'requestRemotePermissionLoad(trigger: "panel-opened", force: true)' in chatview)
    check("RemoteChatView: composer chip injects panel-opened callback",
          "onPermissionPanelOpened: { self.handleRemotePermissionPanelOpened() }" in chatview)
    check("RemoteChatView: onDisappear cancels permission recovery tasks",
          "cancelRemotePermissionRecovery()" in chatview
          and "permissionLoadTask?.cancel()" in chatview
          and "permissionRetryTask?.cancel()" in chatview)
    check("RemoteChatView: retry uses 0.5/1.5/3s policy delays",
          "RemotePermissionRecoveryPolicy.shouldScheduleGateRetry(" in chatview
          and "RemotePermissionRecoveryPolicy.nextGateRetryDelayMilliseconds(retriesUsed: permissionRetryIndex)" in chatview
          and 'requestRemotePermissionLoad(trigger: "retry-\\(retryNumber)", force: true)' in chatview)
    check("RemoteChatView: gate block records skipped diagnostic with reason + trigger",
          "store.recordRemotePermissionLoadSkipped(reason: reason, trigger: trigger)" in chatview)
    check("RemoteChatView: gate block stores reason in state for panel",
          "permissionGateReason = reason" in chatview and "permissionGateBlocked = true" in chatview)
    check("RemoteChatView: retry exhaustion recorded once",
          "store.recordRemotePermissionRetryExhausted(retries: permissionRetryIndex)" in chatview
          and "!permissionRetryExhausted" in chatview)
    check("RemoteChatView: load goes through diagnostics wrapper",
          "await store.loadRemotePermissionWithDiagnostics(trigger: trigger, attempt: attempt)" in chatview)
    check("RemoteChatView: in-flight tracked and exposed to panel",
          "permissionLoadInFlight = true" in chatview
          and "isLoading: permissionLoadInFlight" in chatview)
    check("RemoteChatView: panel shows real load error text trimmed",
          "store.remotePermissionLoadErrorText?.trimmingCharacters(in: .whitespacesAndNewlines)" in chatview
          and "loadErrorMessage: rawLoadError.isEmpty ? nil : rawLoadError" in chatview)

    # 旧实现的一次性注释不应残留为唯一策略。
    check("RemoteChatView: old one-shot comment removed",
          "仅首次会话 load 后自动尝试一次；失败后不随状态层变化重发" not in chatview)

    # --- 策略 + 诊断文件 ---
    check("recovery file: policy enum + mirror delays",
          "enum RemotePermissionRecoveryPolicy {" in recovery
          and "static let gateRetryDelaysMilliseconds: [Int] = [500, 1500, 3000]" in recovery)
    check("recovery file: policy helpers",
          "static func nextGateRetryDelayMilliseconds(retriesUsed: Int) -> Int?" in recovery
          and "static func shouldLoadAfterStateChange(optionsEmpty: Bool," in recovery
          and "static func shouldScheduleGateRetry(optionsEmpty: Bool," in recovery)
    check("recovery file: policy requires previouslyGateBlocked for state reload",
          "guard optionsEmpty, !loadInFlight, !busy, !gateBlockedNow else { return false }\n        return previouslyGateBlocked" in recovery)
    check("recovery file: diagnostics wrapper (start/skipped/empty)",
          "func loadRemotePermissionWithDiagnostics(trigger: String, attempt: Int) async {" in recovery
          and 'appendDiagnostic("permission load start trigger=\\(trigger) attempt=\\(attempt)")' in recovery
          and 'appendDiagnostic("permission load skipped trigger=\\(trigger) reason=\\(diagnosticReasonText(reason))")' in recovery
          and 'appendDiagnostic("permission load empty trigger=\\(trigger) attempt=\\(attempt) reason=\\(reason)")' in recovery)
    check("recovery file: skipped writes real reason into loadErrorText for the panel",
          "remotePermissionLoadErrorText = reason" in recovery)
    check("recovery file: retry scheduled/exhausted diagnostics",
          'appendDiagnostic("permission retry scheduled retry=\\(retryNumber) delay=\\(delayMilliseconds)ms")' in recovery
          and 'appendDiagnostic("permission retry exhausted retries=\\(retries)")' in recovery)
    check("recovery file: diagnostics single-line + capped, no body/credentials",
          "diagnosticReasonText" in recovery and "prefix(80)" in recovery
          and "isNewline" in recovery)
    check("recovery file: wrapper calls store.loadRemotePermission (original RPC path)",
          "await loadRemotePermission()" in recovery)
    check("recovery file: does not touch ModelsPermissions.swift gating branch",
          "if let blocked = remotePermissionGate?() {\n            remotePermissionLoadErrorText = blocked" in models)

    # --- 轮询窗口 ---
    check("RemotePermissionSupport: poll attempts extended to 20",
          "private static let pollAttempts = 20" in support
          and "pollAttempts = 12" not in support)
    check("RemotePermissionSupport: poll interval 200ms (20x200ms = 4s window)",
          "private static let pollIntervalNanoseconds: UInt64 = 200_000_000" in support
          and "150_000_000" not in support)
    check("RemotePermissionSupport: first read is immediate, only remaining attempts sleep",
          "for attempt in 0..<pollAttempts" in support
          and "if attempt < pollAttempts - 1 {" in support
          and "try await Task.sleep(nanoseconds: pollIntervalNanoseconds)" in support)

    # --- 面板空态 ---
    check("PermissionPickerSheet: loading row text",
          "正在读取远程权限…" in picker and "ProgressView()" in picker)
    check("PermissionPickerSheet: real reason row text",
          "暂未获取到权限选项：\\(reason)" in picker
          and "暂未获取到权限选项，当前不会修改任何权限设置。" in picker)
    check("PermissionPickerSheet: old misleading dead text removed",
          "请确认引擎已就绪后重试" not in picker)
    check("PermissionPickerSheet: isLoading/loadErrorMessage defaults keep旧调用兼容",
          "var isLoading: Bool = false" in picker and "var loadErrorMessage: String? = nil" in picker)
    check("PermissionPickerSheet: loading wins over stale reason in empty state",
          "if isLoading {" in picker)
    check("PermissionPickerSheet: empty state uses existing row capsule metrics",
          ".background(HMSheetRowFill(), in: RoundedRectangle(cornerRadius: HMSheetMetrics.rowCornerRadius, style: .continuous))" in picker)

    # --- ChatView 数据通道 ---
    check("HMPermissionPanelInfo: carries isLoading + loadErrorMessage with defaults",
          "var isLoading: Bool = false" in chat and "var loadErrorMessage: String? = nil" in chat)
    check("ChatView: passes provider loading/real reason into PermissionPickerSheet",
          "isLoading: info?.isLoading ?? false," in chat
          and "loadErrorMessage: info?.loadErrorMessage" in chat)
    check("ChatView: onPermissionPanelOpened callback default nil (other call sites unchanged)",
          "var onPermissionPanelOpened: (() -> Void)? = nil" in chat)
    check("ChatView+Composer: chip button notifies before showing picker",
          "onPermissionPanelOpened?()" in composer
          and composer.index("onPermissionPanelOpened?()")
          < composer.index("showPermissionPicker = true", composer.index("onPermissionPanelOpened?()")))

    # --- 行数上限（单文件 <= 1200） ---
    for rel in ("HarnessMobile/RemoteChatView.swift",
                "HarnessMobile/RemoteConversationStore+PermissionRecovery.swift",
                "HarnessMobile/PermissionPickerView.swift",
                "HarnessMobile/ChatView.swift",
                "HarnessMobile/RemotePermissionSupport.swift"):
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
    print("ALL PERMISSION RECOVERY REPLAY CHECKS PASSED")


if __name__ == "__main__":
    main()
