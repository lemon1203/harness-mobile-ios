#!/usr/bin/env python3
"""ChatTimelineWindow 跳转窗口纯逻辑回放（无 Xcode 环境验证窗口状态机）。

镜像 HarnessMobile/ChatTimelineWindow.swift 的 range / hold / focus / expandUp /
expandDown / trimTail / trimHead / resetTail，以及 ChatView+HistoryJump.swift 的
有界跳转与「scrollTo 落空时有限重试」判定，覆盖用户反馈 #1：
长会话轮次导航选第 1 轮，本机 hold 会把 0..<ids.count 全量铺开导致跳转失效。
"""
from __future__ import annotations

PART = 16
MAX_ROWS = 48


class Window:
    def __init__(self) -> None:
        self.session: str | None = None
        self.first: str | None = None
        self.last: str | None = None
        self.follows_tail = True
        self.index = 0
        self.tail = 0

    def back(self, end: int) -> int:
        return max(0, end - PART)

    def range(self, ids: list[str], session: str) -> range:
        if not ids:
            return range(0, 0)
        fallback = range(self.back(len(ids)), len(ids))
        if session != self.session or self.first is None:
            return fallback
        start = ids.index(self.first) if self.first in ids else min(self.index, fallback.start)
        if self.follows_tail:
            end = len(ids)
        elif self.last is not None and self.last in ids:
            end = len(ids) - 1 - ids[::-1].index(self.last) + 1
        else:
            end = min(len(ids), max(start + 1, self.tail))
        upper = min(max(end, start + 1), len(ids))
        return range(start, upper)

    def hold(self, index: int, ids: list[str], session: str) -> None:
        if not 0 <= index < len(ids):
            return
        self.session = session
        self.first = ids[index]
        self.index = index
        self.last = ids[-1]
        self.tail = len(ids)
        self.follows_tail = True

    def focus(self, index: int, ids: list[str], session: str) -> None:
        if not 0 <= index < len(ids):
            return
        self.session = session
        self.first = ids[index]
        self.index = index
        upper = min(len(ids), index + PART)
        self.last = ids[upper - 1]
        self.tail = upper
        self.follows_tail = upper >= len(ids)

    def expand_up(self, index: int, ids: list[str], session: str) -> None:
        if session != self.session or not 0 <= index < len(ids):
            return
        self.first = ids[index]
        self.index = index

    def expand_down(self, ids: list[str], session: str) -> bool:
        if session != self.session or not ids:
            return False
        current = self.range(ids, session)
        if current.stop >= len(ids):
            self.follows_tail = True
            return False
        new_end = min(len(ids), current.stop + PART)
        self.last = ids[new_end - 1]
        self.tail = new_end
        self.follows_tail = new_end >= len(ids)
        return True

    def trim_tail(self, ids: list[str], session: str) -> bool:
        if session != self.session or not ids:
            return False
        current = self.range(ids, session)
        new_end = min(len(ids), current.start + MAX_ROWS)
        if new_end >= current.stop:
            return False
        self.last = ids[new_end - 1]
        self.tail = new_end
        self.follows_tail = False
        return True

    def trim_head(self, ids: list[str], session: str) -> bool:
        if session != self.session or not ids:
            return False
        current = self.range(ids, session)
        new_start = max(current.start, current.stop - MAX_ROWS)
        if new_start <= current.start:
            return False
        self.first = ids[new_start]
        self.index = new_start
        return True

    def reset_tail(self, ids: list[str], session: str) -> None:
        if ids:
            self.hold(self.back(len(ids)), ids, session)


def expand_older_window(w: Window, index: int, ids: list[str], session: str) -> None:
    w.expand_up(index, ids, session)
    w.trim_tail(ids, session)


def simulate_jump_scroll(content_height: float, viewport_height: float,
                         scroll_to_succeeds: bool) -> int:
    """镜像 performJumpScroll 的有限重试：content 长于一屏且仍贴底则重试，最多 3 次。"""
    attempts = 0
    for attempt in range(3):
        attempts = attempt + 1
        if scroll_to_succeeds or content_height <= viewport_height + 50:
            break
    return attempts


def main() -> None:
    ids = [f"m-{i}" for i in range(2000)]
    session = "local-sid"

    # 1) 初始尾窗（16 行，followsTail=true）
    w = Window()
    w.hold(w.back(len(ids)), ids, session)
    assert w.range(ids, session) == range(1984, 2000), "初始尾窗应只铺 16 行"
    assert w.follows_tail

    # 2) 旧行为证据：hold(0) 会把整段长会话 0..<2000 全部铺开
    old = Window()
    old.hold(0, ids, session)
    assert old.range(ids, session) == range(0, 2000), "旧 hold 应复现无界窗口"
    assert old.follows_tail is True

    # 3) 新行为：跳第 1 轮用 focus(0)，只铺 16 行，不贴尾
    w.focus(0, ids, session)
    assert w.range(ids, session) == range(0, PART), "第 1 轮有界窗口应为 0..<16"
    assert w.follows_tail is False
    print("PASS long local turn-1 jump uses bounded 0..<16 window")

    # 4) 第 1 轮 start=0 上滑展开：已在头，窗口不扩张
    expand_older_window(w, w.back(0), ids, session)
    assert w.range(ids, session) == range(0, PART)
    print("PASS turn-1 upward expansion stays at head")

    # 5) 下滑逐段展开更新消息，窗口上限 48，最终贴尾
    steps = 0
    while not w.follows_tail:
        w.expand_down(ids, session)
        w.trim_head(ids, session)
        r = w.range(ids, session)
        assert len(r) <= MAX_ROWS, f"窗口超过 {MAX_ROWS} 行: {len(r)}"
        steps += 1
        assert steps < 300, "下滑展开未收敛"
    assert w.range(ids, session).stop == len(ids)
    assert w.follows_tail is True
    print(f"PASS downward expansion reaches tail in {steps} parts, capped at {MAX_ROWS} rows")

    # 6) 回到底部/发送：中段窗口 resetTail 恢复 16 行尾窗
    mid = Window()
    mid.focus(900, ids, session)
    assert mid.range(ids, session) == range(900, 916)
    assert not mid.follows_tail
    mid.reset_tail(ids, session)
    assert mid.range(ids, session) == range(1984, 2000)
    assert mid.follows_tail
    print("PASS mid-history resetTail restores tail window")

    # 7) 中间轮跳转后上滑展开已加载更早消息，并裁剪下沿保持 <=48 行
    mid.focus(900, ids, session)
    expand_older_window(mid, mid.back(900), ids, session)
    assert mid.range(ids, session) == range(884, 916), f"实际 {mid.range(ids, session)}"
    assert len(mid.range(ids, session)) <= MAX_ROWS
    print("PASS mid-turn upward expansion reveals older rows within bounded window")

    # 8) 普通本机尾窗上滑仍沿用 hold 逐步向上展开
    tail = Window()
    tail.hold(1984, ids, session)
    tail.hold(tail.back(1984), ids, session)
    assert tail.range(ids, session) == range(1968, 2000)
    assert tail.follows_tail
    print("PASS normal local tail-window expansion unchanged")

    # 9) scrollTo 落空有限重试，成功后立即停止，不盲目 sleep 或反复拉扯
    assert simulate_jump_scroll(8000, 800, scroll_to_succeeds=False) == 3
    assert simulate_jump_scroll(8000, 800, scroll_to_succeeds=True) == 1
    assert simulate_jump_scroll(400, 800, scroll_to_succeeds=False) == 1
    print("PASS jump scroll retry stops on success or short content")

    # 10) 有界窗口延迟裁剪的「下方余量」让路门（镜像 ChatView+Timeline.expandOlderWindow）：
    #     视口下方不足一屏且窗口未超硬上限（MAX_ROWS + 96 = 144 行）时先不裁，避免短行时
    #     trim 把 contentOffset 夹回新底边；超硬上限后强制裁剪保证有界。
    def can_trim_tail(below: float, bounds: float, count: int) -> bool:
        if below > bounds:
            return True
        return count > MAX_ROWS + 96

    assert can_trim_tail(800.0, 850.0, 96) is False, "短行窗口 96 行且下方不足一屏应让路"
    assert can_trim_tail(900.0, 850.0, 64) is True, "下方余量足应立即裁剪"
    assert can_trim_tail(10.0, 850.0, 144) is False, "到硬上限这一轮仍让路"
    assert can_trim_tail(10.0, 850.0, 145) is True, "超过硬上限强制裁剪保证有界"
    print("PASS bounded-window tail-trim defer gate (below slack + hard cap)")

    print("ALL TIMELINE WINDOW REPLAY CHECKS PASSED")


if __name__ == "__main__":
    main()
