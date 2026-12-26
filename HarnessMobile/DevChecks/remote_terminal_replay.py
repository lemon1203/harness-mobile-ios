#!/usr/bin/env python3
"""离线回放远程终态 reducer 的决策表（无需 XCTest / Swift 工具链）。

与 RemoteConversationStore.swift 的 terminalLifecycleKinds / seed / isFinishedTurnNumber /
reconcileRuntimeStateWithAuthoritativeHistory 保持同一条规则；仅验证状态机判定，不复制网络层。
"""

TERMINAL_KINDS = {"completed", "aborted", "error", "max-tokens", "interrupted", "forked"}


def canonical_kind(raw):
    value = (raw or "").strip().lower()
    return value if value in TERMINAL_KINDS else None


def mapped_lifecycle(kind):
    if kind == "completed":
        return "completed"
    if kind == "error":
        return "error"
    if kind == "max-tokens":
        return "max-tokens"
    return "stopped"


class Store:
    def __init__(self, items=(), optimistic=0, active_send=False, sending=False,
                 runtime_turn=None, raw_lifecycle=None, raw_turn=None,
                 draft_turn=None, fresh_unstarted=False, live_turns=()):
        self.items = list(items)
        self.optimistic = optimistic
        self.active_send = active_send
        self.sending = sending
        self.runtime_turn = runtime_turn
        self.raw_turn = raw_turn
        self.raw_lifecycle = raw_lifecycle
        self.draft_turn = draft_turn
        self.fresh_unstarted = fresh_unstarted
        self.live_turns = list(live_turns)
        self.terminal_turns = set()
        self.terminal_kinds = {}
        self.max_ended = None

    def seed(self):
        for item in self.items:
            turn = item.get("turn")
            kind = canonical_kind(item.get("turnLifecycleState"))
            if turn is None or kind is None:
                continue
            self.terminal_turns.add(turn)
            self.terminal_kinds[turn] = kind
            self.max_ended = turn if self.max_ended is None else max(self.max_ended, turn)

    def finished(self, turn):
        return turn in self.terminal_turns or (
            self.max_ended is not None and turn <= self.max_ended
        )

    def reconcile(self):
        self.seed()
        runtime = [t for t in (self.raw_turn, self.draft_turn) if t is not None]
        latest = None
        terminals = [
            (item["turn"], canonical_kind(item.get("turnLifecycleState")), i)
            for i, item in enumerate(self.items)
            if item.get("turn") is not None
            and canonical_kind(item.get("turnLifecycleState")) is not None
        ]
        if terminals:
            turn, kind, _ = max(terminals, key=lambda x: (x[0], x[2]))
            latest = (turn, kind)
        highest_history = max(
            [item["turn"] for item in self.items if item.get("turn") is not None],
            default=None,
        )
        highest_live = max(self.live_turns, default=None)
        if runtime:
            turn = max(runtime)
            if self.finished(turn):
                return self.close(turn, self.terminal_kinds.get(turn, "completed"))
            return False
        if latest and self.optimistic == 0 and not self.active_send:
            terminal_turn, terminal_kind = latest
            higher_history = highest_history is not None and highest_history > terminal_turn
            higher_live = highest_live is not None and highest_live > terminal_turn
            if higher_history or higher_live or self.fresh_unstarted:
                return False
            if (self.sending or self.raw_turn is not None or self.draft_turn is not None):
                return self.close(
                    terminal_turn, self.terminal_kinds.get(terminal_turn, terminal_kind)
                )
        return False

    def close(self, turn, kind):
        self.terminal_turns.add(turn)
        self.terminal_kinds[turn] = kind
        self.max_ended = turn if self.max_ended is None else max(self.max_ended, turn)
        self.sending = False
        self.raw_turn = None
        self.raw_lifecycle = None
        self.draft_turn = None
        self.fresh_unstarted = False
        self.active_send = False
        return True


def opening_full(store, turn):
    """开流 cached live-steps full:true：终态轮只忽略/补旧组，不置 sending/running。"""
    store.seed()
    if store.finished(turn):
        return False
    store.sending = True
    store.runtime_turn = turn
    store.raw_turn = turn
    store.raw_lifecycle = "running"
    return True


def check(name, condition):
    if not condition:
        raise AssertionError(name)
    print(f"PASS {name}")


def main():
    completed = [{"turn": 5, "seq": 20, "turnLifecycleState": "completed"}]

    # 根因回放：首屏已完成历史 + 新连接 opening full 重放 cache 的同一已终态轮。
    a = Store(items=completed, sending=False)
    a.seed()
    check("completed history seeds set+E", a.terminal_turns == {5} and a.max_ended == 5)
    check("opening cached full same completed turn ignored",
          opening_full(a, 5) is False and not a.sending and a.raw_lifecycle is None)
    check("reconcile stays idle", a.reconcile() is False and not a.sending)

    # running/缺失不覆盖 explicit terminal。
    b = Store(items=[
        {"turn": 5, "seq": 20, "turnLifecycleState": "completed"},
        {"turn": 5, "seq": 21, "turnLifecycleState": "running"},
        {"turn": 6, "seq": 22},
    ])
    b.seed()
    check("running/missing never override terminal", b.terminal_turns == {5} and b.max_ended == 5)
    check("new higher turn >E still starts running", opening_full(b, 6) is True
          and b.sending and b.raw_lifecycle == "running")
    check("new higher active turn preserved on reconcile", b.reconcile() is False and b.sending)

    # turn/end 丢失：assistant/message 后刷新 history 已完成，收口并清 raw/draft。
    c = Store(items=completed, sending=True, raw_turn=5, raw_lifecycle="running",
              draft_turn=5, fresh_unstarted=False)
    check("dropped turn/end closes via history terminal", c.reconcile() is True
          and not c.sending and c.raw_turn is None and c.draft_turn is None)

    # 迟到 full 同 turn：raw 已被权威收口后再次打开不复活。
    check("late full after reconcile cannot revive", opening_full(c, 5) is False and not c.sending)

    # 新 turn 已开始但旧终态仍在 history：保持新轮运行。
    d = Store(items=completed, sending=True, raw_turn=6, raw_lifecycle="running",
              draft_turn=6)
    check("active newer turn preserved despite older terminal", d.reconcile() is False
          and d.sending and d.raw_lifecycle == "running")

    # 所有非 completed 终态收口：aborted/interrupted/forked -> stopped，error/max-tokens -> 对应失败态。
    for kind in ("aborted", "error", "max-tokens", "interrupted", "forked"):
        s = Store(items=[{"turn": 8, "seq": 80, "turnLifecycleState": kind}],
                  sending=True, raw_turn=8, raw_lifecycle="running", draft_turn=8)
        check(f"{kind} terminal closes active turn", s.reconcile() is True
              and not s.sending and s.raw_turn is None)
        expected = {"error": "error", "max-tokens": "max-tokens"}.get(kind, "stopped")
        check(f"{kind} maps lifecycle {expected}", mapped_lifecycle(kind) == expected)

    # turn/start 新 turn 已开但 assistant/message 丢 turn/end：history terminal 命中 activeTurn ≤ E 收口。
    e = Store(items=[{"turn": 9, "seq": 90, "turnLifecycleState": "aborted"}],
              sending=True, raw_turn=9, raw_lifecycle="running", draft_turn=9)
    check("turn/start active aborted closes", e.reconcile() is True and not e.sending)

    # 未决乐观发送不被旧终态清掉；等待新 turn/start 的 fresh send 也保留。
    f = Store(items=completed, sending=True, optimistic=1)
    check("pending optimistic send survives old terminal", f.reconcile() is False and f.sending)
    g = Store(items=completed, sending=True, fresh_unstarted=True)
    check("fresh unstarted send survives old terminal", g.reconcile() is False and g.sending)

    # 高 turn 已出现在 history（running）时不按旧终态清当前/新轮。
    h = Store(items=completed + [{"turn": 6, "seq": 30, "turnLifecycleState": "running"}],
              sending=True, fresh_unstarted=True)
    check("higher history running turn blocks stale close", h.reconcile() is False and h.sending)
    print("ALL REMOTE TERMINAL REPLAY CHECKS PASSED")


if __name__ == "__main__":
    main()
