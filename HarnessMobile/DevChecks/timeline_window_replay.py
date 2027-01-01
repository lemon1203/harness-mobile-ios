#!/usr/bin/env python3
"""ChatTimelineWindow 跳转窗口纯逻辑回放（无 Xcode 环境验证窗口状态机）。

镜像 HarnessMobile/ChatTimelineWindow.swift 的 range / hold / focus / expandUp /
expandDown / trimTail / trimHead / resetTail，以及 ChatView+HistoryJump.swift 的
有界跳转与「scrollTo 落空时有限重试」判定，覆盖用户反馈 #1：
长会话轮次导航选第 1 轮，本机 hold 会把 0..<ids.count 全量铺开导致跳转失效。
"""
from __future__ import annotations
from pathlib import Path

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

    # ------------------------------------------------------------------
    # 以下为 build 123 新增：上行加载统一闸门 / 锚点残差收敛 / 冷启动贴底
    # （镜像 ChatTimelineWindow.swift 的 ChatOlderLoadGate 与 convergeAnchor）
    # ------------------------------------------------------------------

    class OlderLoadGate:
        """镜像 ChatOlderLoadGate（build 135）：near 只登记（false→true / true→false 都不武装）；
        只有真实手指拖动（.interacting）武装、松手后的 .decelerating 保持武装；.idle / .animating 解除武装；
        take_fire 只进入短冷却（不解除武装），冷却由视口定时器 note_cooldown_elapsed 解除 →
        冷却结束仍 near && armed 可继续连续触发（不需要新手势、不要求 .idle）。"""

        def __init__(self) -> None:
            self.near = False
            self.armed = False
            self.cooling = False

        def reset(self) -> None:
            # 不清 near（与 Swift 版一致）：已挂载触发器在下一次几何变化前仍能读到 near。
            self.armed = False
            self.cooling = False

        def note_phase(self, interacting: bool, decelerating: bool) -> None:
            if interacting:
                self.armed = True
            elif not decelerating:
                self.armed = False

        def set_near(self, value: bool) -> None:
            self.near = value

        def note_cooldown_elapsed(self) -> None:
            self.cooling = False

        def can_fire(self, jumping=False, loading=False, error=False) -> bool:
            return (self.near and self.armed and not self.cooling
                    and not jumping and not loading and not error)

        def take_fire(self, jumping=False, loading=False, error=False) -> bool:
            if not self.can_fire(jumping, loading, error):
                return False
            self.cooling = True
            return True

        def phase(self, name: str) -> None:
            self.note_phase(name == "interacting", name == "decelerating")

    # 11) 新闸门（build 135）：挂载/首屏 near 天生 true 不自动加载；near false→true 不武装；
    #     只有真实拖动（.interacting）武装、松手后的 .decelerating 惯性保持；**不要求 .idle**：
    #     一次 fire 只进入短冷却（视口 160ms 定时器解除），冷却结束仍 near && armed 就继续展开下一段；
    #     停稳 .idle 解除武装 → 静置不再自动加载。
    g = OlderLoadGate()
    g.set_near(True)                       # 挂载：触发器就在 lead 屏内（短尾窗/focus 窗口）
    assert g.armed is False and g.cooling is False
    assert g.take_fire() is False, "near false→true 不得自动武装（挂载首帧不自动展开）"
    for _ in range(50):                    # 内容键变化（prepend 后 baseKey 变）只重启 task，不武装
        assert g.take_fire() is False
    g.phase("interacting")                 # 真实手指拖动 → 武装
    assert g.armed is True
    assert g.take_fire() is True, "持续拖动中（不要求 idle）就应触发第一段"
    assert g.cooling is True, "fire 后进入短冷却"
    for _ in range(20):
        assert g.take_fire() is False, "冷却未结束前不得同帧/过密连续触发"
    g.note_cooldown_elapsed()              # 视口 160ms 定时器解除冷却
    assert g.armed is True, "fire 不再解除武装：同一手势可继续"
    for _ in range(5):
        assert g.take_fire() is True, "冷却结束后仍 near && armed 继续展开下一段（无需新手势）"
        assert g.take_fire() is False
        g.note_cooldown_elapsed()
    g.phase("decelerating")                # 松手后的惯性仍算用户滚动
    assert g.armed is True
    assert g.take_fire() is True
    g.note_cooldown_elapsed()
    g.phase("idle")                        # 停稳 → 解除武装
    assert g.armed is False
    for _ in range(50):
        assert g.take_fire() is False, "停稳静置后不得继续自动加载"
    g.phase("interacting")                 # 新一次真实拖动才恢复
    assert g.take_fire() is True
    print("PASS older-load gate: armed only from real drag; continuous fire per cooldown; idle stops")

    # 12) 一次持续拖动可连续展开多段（无需重新武装）；多次独立手势同样逐段加载直到 hasMore=false；
    #     loading/error/jumping 只阻断、不进入冷却也不消费武装；reset 后须新的真实拖动。
    g = OlderLoadGate()
    g.set_near(True)
    g.phase("interacting")
    assert g.take_fire(loading=True) is False and g.armed is True and g.cooling is False, "loading 阻断且不进入冷却"
    assert g.take_fire(error=True) is False and g.armed is True and g.cooling is False, "error 阻断且不进入冷却"
    assert g.take_fire(jumping=True) is False and g.armed is True and g.cooling is False, "isJumping 阻断且不消费"
    g.reset()
    g.set_near(True)
    assert g.take_fire() is False, "reset 后须新拖动"
    g.phase("interacting")                 # 一次持续按住（真实拖动）——不松手、不等 idle
    remaining = 7
    fires = 0
    for _ in range(200):                   # 一次持续按住：不松手、不等 idle，冷却循环连续 fire
        if g.take_fire():
            fires += 1
            remaining -= 1
            if remaining == 0:
                break
        g.note_cooldown_elapsed()          # 模拟 160ms 冷却定时器到点
    assert remaining == 0 and fires == 7, f"一次持续拖动应连续展开 7 段，实际 {fires}"
    g.note_cooldown_elapsed()
    remaining = 4
    gestures = 0
    while remaining > 0:                   # 多次独立手势（松手停稳再拖）也逐段加载
        gestures += 1
        g.phase("interacting")
        assert g.take_fire() is True
        remaining -= 1
        g.note_cooldown_elapsed()
        g.phase("decelerating"); g.phase("idle")
        assert g.armed is False and g.take_fire() is False, "停稳后不得自动继续"
        assert gestures < 10
    assert gestures == 4
    print("PASS older-load gate: one sustained drag fires 7 segments; loading/error/jumping block without cooldown")

    # 13) near 只登记、不武装（P2-1）：触发器被顶出 lead 屏外再回来 / 卸载重挂（near false→true 抖动）
    #     都不得在无新手势时自动加载；idle 解除武装后几何抖动不触发；.animating（程序化滚动）不触发并解除武装。
    g = OlderLoadGate()
    g.set_near(True)
    g.phase("interacting")
    assert g.take_fire() is True
    g.note_cooldown_elapsed()
    g.set_near(False)                      # 用户继续上滑：触发器被顶出 near 区外
    assert g.take_fire() is False, "触发器在 near 区外不得触发"
    g.phase("decelerating")
    assert g.take_fire() is False, "near=false 时惯性中也不触发"
    g.set_near(True)
    assert g.take_fire() is True, "仍在惯性（armed 保留）中回到 near 区可继续触发"
    g.note_cooldown_elapsed()
    g.phase("idle")
    for _ in range(10):                    # 触发器卸载/替换（start==0 ↔ start>0 互换）的 false→true 抖动
        g.set_near(False); g.set_near(True)
        assert g.take_fire() is False, "触发器替换/几何抖动不得在无新手势时自动触发下一页"
    g.phase("interacting")
    assert g.take_fire() is True
    g.note_cooldown_elapsed()
    g.phase("decelerating")
    g.phase("animating")                   # 程序化 scrollTo 动画：不触发、解除武装
    assert g.armed is False and g.take_fire() is False
    g.set_near(False); g.set_near(True)
    assert g.take_fire() is False, "程序化滚动/锚定补偿不得自动加载"
    g.phase("interacting")
    assert g.take_fire() is True, "之后仍须新的真实拖动"
    print("PASS older-load gate: near only records; no arming without a real drag; animating never fires")

    # 14) 切会话 / 轮次跳转开始与结束 reset：解除武装并清冷却，必须等用户新的上滑拖动；
    #     跳转期间（isJumping）不触发也不消费；远程自动续页共用同一闸门（持续拖动中可连续取页）。
    g = OlderLoadGate()
    g.set_near(True)
    g.phase("interacting")
    assert g.take_fire() is True and g.cooling is True
    g.reset()
    assert g.armed is False and g.cooling is False
    g.set_near(True)
    assert g.take_fire() is False, "reset 后 near=true 不得自动加载"
    g.phase("interacting")
    assert g.take_fire(jumping=True) is False and g.armed is True and g.cooling is False, "跳转期间不触发也不消费"
    g.phase("idle"); g.phase("interacting")
    assert g.take_fire() is True, "跳转结束后新的真实拖动才触发"
    g.note_cooldown_elapsed()
    pages = 3                              # 远程自动续页：同一次持续拖动内冷却循环连续取页
    while pages > 0:
        if g.take_fire():
            pages -= 1
        g.note_cooldown_elapsed()
    assert pages == 0
    g.phase("idle")
    assert g.take_fire() is False
    g.phase("interacting")
    assert g.take_fire() is True, "远程新页到顶后（同一次拖动/惯性中）可继续自动翻下一页"
    print("PASS older-load gate: session/jump reset and shared remote auto-page gate")

    # 15) 锚点残差收敛（镜像 ChatTimelineViewport.convergeAnchor）：
    #     屏幕坐标 screen = 锚行内容坐标 − offset；KVO 首遍只补首次正增长，残差由收敛循环补齐，
    #     多 pass 增长 / 首次 delta=0 / KVO 误补尾部增长都能回到原屏幕位置。
    def simulate_anchor(offset, base_min_y, growth_passes, kvo_first_pass=True, tail_growth=0.0):
        screen_y = base_min_y - offset
        content_min_y = base_min_y
        offset_now = offset
        if kvo_first_pass:
            offset_now += tail_growth          # 模拟 KVO 把同期尾部增长误补进 offset
        kvo_armed = kvo_first_pass
        applied = 0
        for growth in growth_passes:
            content_min_y += growth
            if kvo_armed:
                offset_now += growth           # 首次正增长：同一次布局的 KVO 当帧补偿
                kvo_armed = False
            for _ in range(8):
                delta = (content_min_y - offset_now) - screen_y
                if abs(delta) <= 0.5:
                    break
                offset_now += delta
                applied += 1
            # 收敛循环的 quiet 计数在每拍 |delta|<=0.5 时累计；多 pass 之间布局会更新
        return offset_now, content_min_y, screen_y, applied

    for passes, kvo in [([200.0], True), ([200.0, 60.0, 30.0], True),
                        ([200.0, 60.0, 30.0], False), ([120.0, 0.0, 44.0, 17.0], True)]:
        off, cmin, sy, applied = simulate_anchor(400.0, 1000.0, passes, kvo_first_pass=kvo)
        assert abs((cmin - off) - sy) <= 0.5, f"锚行屏幕位置未复原: {cmin - off} vs {sy}"
        assert applied <= 8
    # KVO 误把尾部流式增长当上方插入：收敛把它反向抵消，offset 回到原值
    off, cmin, sy, applied = simulate_anchor(400.0, 1000.0, [150.0], kvo_first_pass=True,
                                             tail_growth=90.0)
    assert abs((cmin - off) - sy) <= 0.5
    assert applied >= 1, "误补的尾部增长应由残差收敛反向抵消"
    # 锚行几何尚未回报（anchorY == nil，P2-3）：兜底按 contentSize 增长补一次（observeGrowth cap 1）
    def fallback_growth(expected_h, first_growth, second_growth):
        offset = 1000.0
        remaining = 1
        for grown in (first_growth, second_growth):
            if grown > 0 and remaining > 0:
                remaining -= 1
                offset += grown
        return offset
    assert fallback_growth(600.0, 36.0, 80.0) == 1036.0, "几何缺失兜底：只补首次增长（cap 1）"
    # 无任何上方增长（远程显式翻页只 prepend 进 store、窗口行不变）：offset 不动
    off, cmin, sy, applied = simulate_anchor(400.0, 1000.0, [], kvo_first_pass=False)
    assert off == 400.0 and applied == 0
    print("PASS anchor convergence: multi-pass growth / zero-initial KVO / tail mis-compensation")

    # 16) 让路门加强：下方余量须 ≥ 裁掉行高之和 + 半屏（旧门 below > 一屏在长行时会被 clamp 夹回）。
    def can_trim_tail_v2(below: float, bounds: float, count: int, trimmed_height: float) -> bool:
        if count > MAX_ROWS + 96:
            return True
        return below >= trimmed_height + bounds * 0.5

    assert can_trim_tail_v2(850.0, 850.0, 60, 16 * 100.0) is False, "将被裁掉的行很高时不能裁（会 clamp）"
    assert can_trim_tail_v2(1200.0, 850.0, 60, 16 * 40.0) is True, "短行且余量足时照常裁剪"
    assert can_trim_tail_v2(10.0, 850.0, 144, 16 * 200.0) is False, "未到硬上限时继续让路"
    assert can_trim_tail_v2(10.0, 850.0, 145, 16 * 200.0) is True, "超过硬上限强制裁剪保证有界"
    print("PASS bounded-window tail-trim gate v2 (trimmed height + half-screen slack)")

    # 17) 冷启动/切会话 reveal 贴底：空态 ScrollView 建在 top，消息分多 pass 撑高；
    #     有限轮（≤6，间隔 40ms，与 revealBottom 同步）无动画贴底，距底 ≤1.5pt 停；
    #     用户一拖动/惯性即放弃；短内容 bottom 对齐底部无空白。
    def simulate_reveal(content_passes, viewport, start_offset=0.0, dragging_at=None):
        content = 0.0
        offset = start_offset
        attempts = 0

        def distance():
            return content - (offset + viewport)

        for i, growth in enumerate(content_passes):
            content += growth
            if dragging_at is not None and i >= dragging_at:
                continue                       # 用户接管后 reveal 不再介入（保留用户滚动）
            if i == 0:
                # 第一次 reveal 尝试：内容刚就绪（可能仍短于视口）
                for attempt in range(6):
                    attempts += 1
                    offset = max(0.0, content - viewport)   # scrollTo(bottom anchor, .bottom)
                    if distance() <= 1.5:
                        break
                    if attempt == 5:
                        break
                    # 下一轮由后续 content pass 触发（这里每 pass 重跑一轮，模拟 40ms 重试）
                    break
                continue
            for attempt in range(6):
                attempts += 1
                offset = max(0.0, content - viewport)
                if distance() <= 1.5:
                    break
                if attempt == 5:
                    break
        return offset, content, distance(), attempts

    # 内容分 3 次撑高：reveal 每轮都贴到新底，最终距底 ≤1.5pt
    off, content, dist, attempts = simulate_reveal([1200.0, 500.0, 300.0], 800.0)
    assert dist <= 1.5, f"冷启动首屏应贴最新底部，距底 {dist}"
    # 短内容：minHeight 帧把 contentSize 撑到可见区高度（800），reveal 在 offset 0 即停。
    # 注意：修复前「minHeight 帧顶对齐」时 distance 同样 = 0（ChatBottomFollow 看不见空白），
    # 但 VStack 贴在帧顶 → 末条与 composer 之间仍有空白；由用例 18 的帧对齐镜像单独断言。
    off, content, dist, attempts = simulate_reveal([300.0], 800.0)
    assert off == 0.0 and abs(max(content, 800.0) - (off + 800.0)) < 0.01, "短内容帧高=可见区，reveal 立即停"
    off, content, dist, attempts = simulate_reveal([1200.0, 500.0, 300.0], 800.0, dragging_at=1)
    assert dist > 1.5, "用户拖动接管后 reveal 不得继续把列表拖回底部"
    print("PASS cold-start reveal: lands on latest bottom across layout passes, yields to user drag")

    # 18) 短内容贴底（P1-1 / P2-6）：`timelineRowsFrame` 的 minHeight 帧恒 ≥ 可见区高度，
    #     ScrollView `.alignment(.bottom)` role 没有「小于可见区」的余量可用；必须由非空时
    #     `minHeight: visibleHeight, alignment: .bottom` 把 VStack 压到可见区底部（空态保持 top）。
    def short_content_gap(content_h: float, visible_h: float, pins_to_bottom: bool) -> float:
        frame_h = max(content_h, visible_h)        # SwiftUI .frame(minHeight: visibleHeight)
        if content_h >= frame_h:
            return 0.0
        # 顶对齐：VStack 贴在帧顶 → 最后一条消息下方留白 = 帧高 − 内容高
        # 底对齐：VStack 贴在帧底 → 留白 0
        return 0.0 if pins_to_bottom else frame_h - content_h

    # 修前（minHeight 帧 alignment: .top）：仍有空白 —— 此断言抓 P1-1（应保留为「顶对齐会留白」的证据）
    assert short_content_gap(300.0, 800.0, pins_to_bottom=False) == 500.0, "minHeight 顶对齐 ⇒ 仍有 500pt 空白"
    assert short_content_gap(700.0, 800.0, pins_to_bottom=False) == 100.0
    # 修后（非空 pinsToBottom=True）：任意短内容都贴底无空白
    for content_h in (40.0, 300.0, 700.0, 800.0):
        assert short_content_gap(content_h, 800.0, pins_to_bottom=True) == 0.0
    # 空态保持 top（无消息时的空态视图仍顶对齐）
    assert short_content_gap(200.0, 800.0, pins_to_bottom=False) == 600.0
    # 内容高 ≥ 可见区：minHeight 帧不生效，两种对齐等价
    assert short_content_gap(1200.0, 800.0, pins_to_bottom=True) == 0.0
    assert short_content_gap(1200.0, 800.0, pins_to_bottom=False) == 0.0
    # 生成中不足一屏（内容 300 → 400 流式增长）：底对齐下留白恒 0，最后一条始终贴着 composer
    assert short_content_gap(300.0, 800.0, pins_to_bottom=True) == 0.0
    assert short_content_gap(400.0, 800.0, pins_to_bottom=True) == 0.0
    print("PASS short-content bottom pinning: minHeight frame alignment (top = blank, bottom = pinned)")

    # 19) ChatBottomFollow 分支镜像（P1-2 键盘收起视口变高 / P1-3 内容尾部收缩）：
    #     metrics: content(contentHeight) / offset / inset(bottomInset) / distance；
    #     at_bottom == followBottom；返回 (action, animated) 或 None。
    def bottom_follow_action(old, new, at_bottom, follows_tail, threshold=25.0):
        content_delta = new["content"] - old["content"]
        offset_delta = new["offset"] - old["offset"]
        inset_delta = new["inset"] - old["inset"]
        distance_delta = new["distance"] - old["distance"]
        new_distance = new["distance"]
        if offset_delta < -0.5 and new_distance > threshold:
            return ("atBottom=false", False)
        if content_delta > 0:
            if at_bottom and follows_tail:
                return ("follow", False)
            return None
        if content_delta < 0:
            if at_bottom and follows_tail:
                return ("follow", False)
            return None
        room_shrank_only = inset_delta > 0.5 and distance_delta > 0 and distance_delta <= inset_delta + 1
        if at_bottom and abs(offset_delta) < 0.5 and distance_delta > 0 and new_distance > threshold:
            return ("follow", True)
        if at_bottom and room_shrank_only and distance_delta > 0 and new_distance > threshold:
            return ("follow", False)
        if (not at_bottom) and follows_tail and offset_delta > 0.5 and new_distance <= threshold:
            return ("atBottom=true", False)
        # 视口变高（键盘收起 / 底部浮动列变矮）：distance 会变成 ≤0 的负值，不能用 new_distance > threshold
        # 过滤；offset/内容高度未变而 distance 明显变小已唯一说明可见区变高 → follow(false)（强制贴底）。
        if at_bottom and follows_tail and abs(offset_delta) < 0.5 and distance_delta < -0.5:
            return ("follow", False)
        return None

    # 键盘收起（P1-2）真实 at-bottom 数值：
    #   收起前在底：content 3000, offset 1400, inset 320, bounds 1920
    #     → distance = content + inset − (offset + bounds) = 3000 + 320 − (1400 + 1920) = 0。
    #   收起后 bounds 增高 K=320（offset 未变）→ distance = 3000 + 320 − (1400 + 2240) = −320（≤0 负值）。
    old_kb_hide = {"content": 3000.0, "offset": 1400.0, "inset": 320.0, "distance": 0.0}
    new_kb_hide = {"content": 3000.0, "offset": 1400.0, "inset": 320.0, "distance": -320.0}
    act = bottom_follow_action(old_kb_hide, new_kb_hide, at_bottom=True, follows_tail=True)
    assert act == ("follow", False), "键盘收起（distance 0→−320）跟随中必须无动画补底；不得用 distance>threshold 过滤"

    # 镜像 ChatView+Timeline.scrollToBottom：follow(animated) → force = !animated；
    # `if !force, observedTailLayout, timeline.atEnd { break }`（atEnd = distance ≤ 25，负值也为 true）。
    def scroll_to_bottom_rolls(animated: bool, at_end: bool, observed_tail_layout: bool = True) -> bool:
        force = not animated
        if (not force) and observed_tail_layout and at_end:
            return False
        return True

    def at_end(distance: float, threshold: float = 25.0) -> bool:
        return distance <= threshold

    assert at_end(new_kb_hide["distance"]) is True
    assert scroll_to_bottom_rolls(act[1], at_end(new_kb_hide["distance"])) is True, \
        "follow(false) → animated=false → force=true 跳过 atEnd 早退，必须真的滚到底"
    # 反证（reviewer P1-2 阻断 2）：同一事件若用 follow(true)（animated=true/force=false），
    # atEnd（−320 ≤ 25）会让 scrollToBottom 直接 break 不滚。
    assert scroll_to_bottom_rolls(True, at_end(new_kb_hide["distance"])) is False
    # 反证（reviewer P1-2 阻断 1）：上一版分支的 `new.distance > threshold` 过滤对真实 at-bottom 值不命中。
    def legacy_requires_positive_distance(old, new, at_bottom, follows_tail, threshold=25.0):
        if (at_bottom and follows_tail and abs(new["offset"] - old["offset"]) < 0.5
                and (new["distance"] - old["distance"]) < -0.5 and new["distance"] > threshold):
            return ("follow", True)
        return None

    assert legacy_requires_positive_distance(old_kb_hide, new_kb_hide, True, True) is None, \
        "旧条件 new.distance > 25 对 distance 0→−320 永不命中（reviewer 阻断 1）"
    # 多帧视口增长 / 重复回调仍补底
    for _ in range(3):
        assert bottom_follow_action(old_kb_hide, new_kb_hide, at_bottom=True, follows_tail=True) == ("follow", False)
    # 视口变高但旧 distance 在 25pt 阈值内（如轻微 inset 变化 20 → −300）：同样 follow(false)
    old_kb_mild = {"content": 3000.0, "offset": 1400.0, "inset": 320.0, "distance": 20.0}
    new_kb_mild = {"content": 3000.0, "offset": 1400.0, "inset": 320.0, "distance": -300.0}
    assert bottom_follow_action(old_kb_mild, new_kb_mild, at_bottom=True, follows_tail=True) == ("follow", False)
    # 底部浮动列变矮（inset 320→120，distance 0→−200）：同为可见区变高 → follow(false)
    old_inset = {"content": 3000.0, "offset": 1400.0, "inset": 320.0, "distance": 0.0}
    new_inset = {"content": 3000.0, "offset": 1400.0, "inset": 120.0, "distance": -200.0}
    assert bottom_follow_action(old_inset, new_inset, at_bottom=True, follows_tail=True) == ("follow", False)
    assert bottom_follow_action(old_kb_hide, new_kb_hide, at_bottom=False, follows_tail=True) is None, "读历史不拉回"
    assert bottom_follow_action(old_kb_hide, new_kb_hide, at_bottom=True, follows_tail=False) is None, "有界窗口不补滚"

    # 拖动收键盘（reviewer-49 P1）：镜像 ChatBottomFollow.onScrollPhaseChange 的 `.idle` 分支。
    # `.interacting` 先把 atBottom 清 false（HMChatDragKeyboardDismissBridge 在 pan .began 就 resignFirstResponder），
    # 键盘收起期间视口变高的几何回调因 atBottom=false 跳过；慢拖/按住到键盘收完再松手 → `.idle` 后
    # 不再有几何回调，所以 `.idle` 里（followsTail 时）必须：distance ≤ 25 恢复 atBottom=true，
    # 且 distance < -0.5（内容底已高于视口底）时 force 贴底 follow(false)。
    def idle_action(distance: float, at_bottom: bool, follows_tail: bool, threshold: float = 25.0):
        """返回 (atBottom_after, action)；action 为 ("follow", False) 或 None。"""
        if not follows_tail:
            return at_bottom, None
        new_at_bottom = at_bottom
        if distance <= threshold and not at_bottom:
            new_at_bottom = True
        action = ("follow", False) if distance < -0.5 else None
        return new_at_bottom, action

    # 情形 A：拖动开始 atBottom=false → 键盘收起（distance −320）→ 松手 .idle：恢复 atBottom=true 且必须 force 贴底
    ab, act = idle_action(-320.0, False, follows_tail=True)
    assert ab is True and act == ("follow", False), "拖动收键盘后 .idle 必须恢复跟随并 force 贴底"
    assert scroll_to_bottom_rolls(act[1], at_end(-320.0)) is True, "follow(false)=force 跳过 atEnd 早退，真的滚到底"
    # 情形 B：拖动中已恢复 atBottom=true 但 distance 仍为负（−200）→ .idle 仍须 force 贴底
    ab, act = idle_action(-200.0, True, follows_tail=True)
    assert ab is True and act == ("follow", False), "atBottom 已 true 但 distance<0，.idle 仍须补底"
    # 情形 C：长内容上滑读历史后 idle（distance 正、atBottom=false）→ 不恢复跟随、不滚动
    ab, act = idle_action(300.0, False, follows_tail=True)
    assert ab is False and act is None, "上滑读历史 distance 为正不得拉回"
    # 情形 D：短内容 idle distance<0（本就贴底，可接受）→ 恢复跟随且 follow(false) 无副作用
    ab, act = idle_action(-50.0, False, follows_tail=True)
    assert ab is True and act == ("follow", False)
    # 有界历史窗口（!followsTail）：.idle 不恢复 atBottom、不补滚（distance 负只是窗口底边）
    ab, act = idle_action(-200.0, False, follows_tail=False)
    assert ab is False and act is None
    # 已停稳在底（distance 0~25、atBottom=true）：无动作
    ab, act = idle_action(10.0, True, follows_tail=True)
    assert ab is True and act is None
    ab, act = idle_action(0.0, False, follows_tail=True)
    assert ab is True and act is None

    # 内容收缩（P1-3）：回合结束移除运行状态占位 32pt → contentDelta < 0
    old_shrink = {"content": 3000.0, "offset": 1400.0, "inset": 320.0, "distance": 0.0}
    new_shrink = {"content": 2968.0, "offset": 1400.0, "inset": 320.0, "distance": -32.0}
    assert bottom_follow_action(old_shrink, new_shrink, at_bottom=True, follows_tail=True) == ("follow", False), \
        "占位收起后跟随中立即无动画补底（修复前 contentDelta<0 直接 return → 空 32pt）"
    assert bottom_follow_action(old_shrink, new_shrink, at_bottom=False, follows_tail=True) is None, "读历史不补"
    assert bottom_follow_action(old_shrink, new_shrink, at_bottom=True, follows_tail=False) is None, "非尾窗口不补"
    # 系统 clamp 到新底（offsetDelta<0 但新 distance≈0 ≤ threshold）：不误判为用户上滑，仍补一次
    new_clamp = {"content": 2968.0, "offset": 1368.0, "inset": 320.0, "distance": 0.0}
    assert bottom_follow_action(old_shrink, new_clamp, at_bottom=True, follows_tail=True) == ("follow", False)
    # 键盘弹出（既有分支不回归）：distanceDelta > 0、offsetDelta = 0 → follow(true)
    old_kb_show = {"content": 3000.0, "offset": 1400.0, "inset": 320.0, "distance": 0.0}
    new_kb_show = {"content": 3000.0, "offset": 1400.0, "inset": 320.0, "distance": 320.0}
    assert bottom_follow_action(old_kb_show, new_kb_show, at_bottom=True, follows_tail=True) == ("follow", True)
    # 内容长高（流式追加 / prepend）：跟随中 follow(false)；读历史不滚
    old_grow = {"content": 3000.0, "offset": 1300.0, "inset": 320.0, "distance": 100.0}
    new_grow = {"content": 3040.0, "offset": 1300.0, "inset": 320.0, "distance": 140.0}
    assert bottom_follow_action(old_grow, new_grow, at_bottom=True, follows_tail=True) == ("follow", False)
    assert bottom_follow_action(old_grow, new_grow, at_bottom=False, follows_tail=True) is None
    # 用户上滑（offsetDelta < -0.5 且 distance > threshold）：先退出跟随，绝不拉回
    old_up = {"content": 3000.0, "offset": 1300.0, "inset": 320.0, "distance": 100.0}
    new_up = {"content": 3000.0, "offset": 1200.0, "inset": 320.0, "distance": 200.0}
    assert bottom_follow_action(old_up, new_up, at_bottom=True, follows_tail=True) == ("atBottom=false", False)
    # 读历史时视口变高（atBottom=false）：不得拉回
    old_read = {"content": 3000.0, "offset": 1200.0, "inset": 320.0, "distance": 200.0}
    new_read = {"content": 3000.0, "offset": 1200.0, "inset": 320.0, "distance": 60.0}
    assert bottom_follow_action(old_read, new_read, at_bottom=False, follows_tail=True) is None
    print("PASS ChatBottomFollow branches: keyboard-hide viewport growth, drag-dismiss idle settle, tail shrink, clamp, grow, scroll-up")

    # ------------------------------------------------------------------
    # 以下为 build 135 新增：上滑历史加载无缝化（连续自动展开 + 自动续页 + 无阻断提示）
    # ------------------------------------------------------------------

    # 20) 一次持续上滑 = 连续多段展开（远程有界窗口；镜像 expandOlderWindow：expandUp + 隔帧 trimTail）：
    #     armed 由真实拖动产生；冷却循环连续 fire；每段向上展开 16 行；裁尾后窗口恒 <= 48 行（瞬时最多 48+16）；
    #     锚行（展开前窗口首行）屏幕位置不跳；到已加载头部（start==0）后触发器卸载、不再 fire。
    ROW_H = 120.0
    VIEW_H = 800.0
    LEAD_SCREENS = 1.0
    PAD = 5 * ROW_H          # 顶部 padding + 触发器到内容顶的常数近似（near 判定里的固定项）
    COOLDOWN = 0.16          # 与 ChatTimelineViewport.olderCooldown 一致
    REST = 0.04              # 触发器冷却后的短布局稳定拍
    TRIM_DELAY = 0.06        # expandOlderWindow 的隔帧裁尾延迟

    def run_remote_drag(total_rows=160, start_index=64, seconds=14.0, row_h=ROW_H,
                        speed=1200.0, lead=LEAD_SCREENS, view=VIEW_H, pad=PAD, hold=False):
        """模拟远程有界窗口里用户持续向上拖。返回 (fires, window, ids, session, offset, anchor_ok, max_rows)。"""
        ids = [f"d-{i}" for i in range(total_rows)]
        session = "remote"
        w = Window()
        w.focus(start_index, ids, session)          # 远端窗口 [start, start+16)，followsTail=False
        offset = 0.0                                # 内容顶到视口的距离（用户停在触发器附近）
        gate = OlderLoadGate()
        gate.set_near(True)
        gate.phase("interacting")                   # 按住持续上滑（真实拖动）
        cooling_until = 0.0
        trims = []
        fires = 0
        anchor_ok = True
        max_rows_seen = 0
        t = 0.0
        dt = 1.0 / 60.0
        while t < seconds:
            if not hold and t < seconds - 0.5:
                offset = max(0.0, offset - speed * dt)   # 手指向上拖（到顶回弹夹在 0）
            for trim_t in list(trims):
                if trim_t <= t:
                    w.trim_tail(ids, session)
                    trims.remove(trim_t)
                    assert len(w.range(ids, session)) <= MAX_ROWS, "隔帧裁尾后窗口必须回到 <= 48 行"
            max_rows_seen = max(max_rows_seen, len(w.range(ids, session)))
            r = w.range(ids, session)
            if r.start == 0:
                # 已到已加载头部：远程由顶部自动续页触发器接手（本场景不模拟取页），展开触发器卸载 → 不再 fire
                gate.set_near(False)
                gate.phase("idle")
                t += dt
                continue
            near = offset < lead * view + pad
            gate.set_near(near)
            if t >= cooling_until:
                gate.note_cooldown_elapsed()
            if gate.take_fire():
                anchor = w.first
                anchor_idx = ids.index(anchor)
                before_screen = (anchor_idx - r.start) * row_h - offset
                new_start = w.back(r.start)
                assert new_start < r.start, "窗口未到头部却无法继续向上展开"
                w.expand_up(new_start, ids, session)
                offset += (r.start - new_start) * row_h       # anchoredAbove：内容高度 KVO 首遍补偿
                trims.append(t + TRIM_DELAY)                  # expandOlderWindow：隔帧裁尾
                after = w.range(ids, session)
                after_screen = (ids.index(anchor) - after.start) * row_h - offset
                anchor_ok = anchor_ok and abs(after_screen - before_screen) <= 0.001
                fires += 1
                cooling_until = t + COOLDOWN + REST
            t += dt
        for trim_t in list(trims):                 # 收尾：把剩余的隔帧裁尾跑完
            w.trim_tail(ids, session)
            trims.remove(trim_t)
        return fires, w, ids, session, offset, anchor_ok, max_rows_seen

    fires, w, ids, session, offset, anchor_ok, max_rows_seen = run_remote_drag()
    assert fires == 4, f"64→48→32→16→0 应一次持续拖动连续 4 段，实际 {fires}"
    assert w.range(ids, session) == range(0, MAX_ROWS), f"应展开到已加载头部并保持有界，实际 {w.range(ids, session)}"
    assert anchor_ok, "每段展开的锚行屏幕位置必须保持不动（anchoredAbove 硬保）"
    assert max_rows_seen <= MAX_ROWS + PART, f"瞬时窗口不应超过 {MAX_ROWS + PART} 行，实际 {max_rows_seen}"
    assert w.follows_tail is False
    assert w.first == ids[0]
    print(f"PASS continuous drag expands {fires} segments in one gesture, bounded <= {MAX_ROWS} rows, anchor holds")

    # 21) 远程自动续页 → 自动展开新页一段 → hasMore=false → 可展开到 ids[0]（第一条）：
    #     镜像 ChatAutoOlderPageTrigger + beginRemoteOlderLoad(automatic:) + expandOlderWindow：
    #     - 只在 start==0 && hasMore && !loading && 无错时自动取页（一次一页，在途去重）；
    #     - 取页成功后自动展开新页紧邻锚行的 16 行（锚定 + 隔帧裁尾，窗口 <= 48 行）；
    #     - 同一次持续拖动（armed 保持、冷却循环）继续展开已加载行 → 再到头部 → 再取页，直到 hasMore=false；
    #     - 最终 window.first == ids[0]、窗口 start==0；之后不再取页。
    def run_remote_auto_pages(total_server=180, page=50):
        session = "remote-auto"
        ids = [f"a-{i}" for i in range(total_server - page, total_server)]   # 初始 thin 首页：最后 50 行
        has_more = True
        w = Window()
        w.hold(len(ids) - PART, ids, session)                               # 初始尾窗 16 行
        gate = OlderLoadGate()
        gate.set_near(True)
        gate.phase("interacting")                                           # 用户持续上滑（真实拖动中）
        fires = fetches = expands = 0
        inflight = False
        for _ in range(400):
            r = w.range(ids, session)
            start = r.start
            gate.set_near(True)                                             # 用户持续上滑，触发器在 lead 屏内
            if start > 0:
                # 已加载的更早行：靠近顶部自动连续展开（ChatLoadOlderTrigger，无需新手势/不要求 idle）
                if gate.take_fire():
                    fires += 1
                    anchor = w.first
                    above = w.back(start)
                    assert above < start
                    w.expand_up(above, ids, session)
                    w.trim_tail(ids, session)                               # 隔帧裁尾
                    after = w.range(ids, session)
                    assert len(after) <= MAX_ROWS, f"展开/裁尾后窗口超过 {MAX_ROWS} 行: {len(after)}"
                    assert after.start <= ids.index(anchor) < after.stop, "锚行必须留在窗口内"
                    expands += 1
                    gate.note_cooldown_elapsed()
                else:
                    assert gate.cooling
                    gate.note_cooldown_elapsed()
            else:
                # 窗口顶到已加载头部：自动续页（若还有更多、无在途、无错误）
                if not has_more:
                    break
                if gate.take_fire():
                    fires += 1
                    assert not inflight, "在途去重：同一时刻只能有一页在途"
                    inflight = True
                    fetches += 1
                    anchor = w.first
                    older_count = min(page, total_server - len(ids))
                    older = [f"a-{i}" for i in range(total_server - len(ids) - older_count,
                                                     total_server - len(ids))]
                    ids[:0] = older                                         # store 只 prepend 一页
                    has_more = total_server - len(ids) > 0
                    inflight = False
                    # 成功后自动展开新页紧邻锚行的一段（beginRemoteOlderLoad → expandOlderWindow）
                    anchor_idx = ids.index(anchor)
                    assert anchor_idx > 0, "新页应在锚行之前"
                    above = w.back(anchor_idx)
                    w.expand_up(above, ids, session)
                    w.trim_tail(ids, session)
                    after = w.range(ids, session)
                    assert len(after) <= MAX_ROWS, f"自动展开/裁尾后窗口超过 {MAX_ROWS} 行: {len(after)}"
                    assert after.start <= ids.index(anchor) < after.stop, "锚行必须留在窗口内"
                    expands += 1
                    gate.note_cooldown_elapsed()
                else:
                    assert gate.cooling
                    gate.note_cooldown_elapsed()
        return ids, w, has_more, fires, fetches, expands

    ids, w, has_more, fires, fetches, expands = run_remote_auto_pages()
    assert fetches == 3, f"180 条 / 每页 50：初始 50 行后应自动续 3 页，实际 {fetches}"
    assert has_more is False
    r = w.range(ids, "remote-auto")
    assert r.start == 0 and w.first == ids[0] == "a-0", f"应能展开到第一条 ids[0]，实际 {r} / {w.first}"
    assert len(r) <= MAX_ROWS
    assert fires == expands, "每次 fire 恰好一次 expandUp（取页成功后的自动展开也算一段）"
    assert fetches == 3 and expands > fetches
    # 在途去重 / 入口守卫（镜像 beginRemoteOlderLoad 的 guard）：在途、未到头部、hasMore=false 都不允许再取页
    def can_begin_remote_older(loading_older, has_more_flag, at_head):
        return has_more_flag and not loading_older and at_head
    assert can_begin_remote_older(True, True, True) is False, "在途时不得再发起第二页"
    assert can_begin_remote_older(False, True, False) is False, "窗口未到已加载头部不得翻页"
    assert can_begin_remote_older(False, False, True) is False, "hasMore=false 不再翻页"
    assert can_begin_remote_older(False, True, True) is True
    print(f"PASS remote auto pages: {fetches} auto fetches + {expands} auto-expands -> hasMore=false, reaches ids[0]")

    # 22) 静置不失控：手指按住不动（无位移）时每次展开都把顶部触发器推远，near 变 false 即停（有限续摊）；
    #     松手停稳（idle）后 armed 清零，之后几何/内容变化让 near 重新为 true 也不自动加载。
    f_long, w_long, ids_long, s_long, off_long, _, _ = run_remote_drag(
        total_rows=160, start_index=60, seconds=3.0, row_h=120.0, hold=True)
    assert f_long == 1, f"长行按住不动最多续摊 1 段（16×120pt 把触发器推出 1 屏 lead），实际 {f_long}"
    assert off_long >= LEAD_SCREENS * VIEW_H + PAD, "展开后顶部触发器应远离 near 区"
    f_short, w_short, ids_short, s_short, off_short, _, max_short = run_remote_drag(
        total_rows=160, start_index=60, seconds=3.0, row_h=40.0, hold=True)
    assert 1 <= f_short <= 4, f"短行按住不动只允许有限续摊（受 near/offset 约束），实际 {f_short}"
    assert off_short >= LEAD_SCREENS * VIEW_H + PAD
    assert len(w_short.range(ids_short, s_short)) <= MAX_ROWS
    g = OlderLoadGate()
    g.set_near(True)
    g.phase("interacting"); g.phase("idle")
    assert g.armed is False
    g.set_near(False); g.set_near(True)    # 停稳后几何/内容变化让 near 重新 true
    assert g.take_fire() is False, "idle 后 near 再 true 也不自动加载"
    g.phase("interacting")
    assert g.take_fire() is True, "只有新的真实拖动才恢复"
    print(f"PASS static hold bounded (long rows {f_long} fire, short rows {f_short} fires); idle never auto-loads")

    # 23) 本机自动连续（尾窗 hold 模型 + loadOlderPage）：一次持续拖动连续 hold 向上展开 16 行/段；
    #     到已加载头部（start==0）且有 hasMore 时自动 loadOlderPage（prepend 一页），继续连续展开，
    #     直到 hasMore=false 且 window.first == ids[0]（第一条）；期间不需要新手势/不要求 idle。
    def run_local_auto(total_history=200, initial_loaded=130, page=40):
        session = "local"
        ids = [f"c-{i}" for i in range(total_history - initial_loaded, total_history)]   # 初始已加载：最后 130 行
        has_more = True
        w = Window()
        w.hold(len(ids) - PART, ids, session)               # 初始尾窗 16 行（followsTail）
        gate = OlderLoadGate()
        gate.set_near(True)
        gate.phase("interacting")                           # 用户一次持续上滑
        fires = expands = pages = 0
        for _ in range(400):
            r = w.range(ids, session)
            start = r.start
            if start > 0:
                if gate.take_fire():
                    fires += 1
                    above = w.back(start)
                    assert above < start
                    w.hold(above, ids, session)             # 本机尾窗：hold 向上展开 16 行（保持 followsTail）
                    assert w.range(ids, session).start == above
                    expands += 1
                    gate.note_cooldown_elapsed()
                else:
                    assert gate.cooling
                    gate.note_cooldown_elapsed()
            else:
                if not has_more:
                    break
                if gate.take_fire():
                    fires += 1
                    pages += 1
                    older_count = min(page, total_history - len(ids))
                    older = [f"c-{i}" for i in range(total_history - len(ids) - older_count,
                                                     total_history - len(ids))]
                    ids[:0] = older                         # loadOlderPage：store prepend 一页，窗口仍停在原行
                    has_more = total_history - len(ids) > 0
                    r2 = w.range(ids, session)
                    assert r2.start > 0, "prepend 后原窗口首行下移 → start > 0，下一段由 loadOlderPart 展开"
                    gate.note_cooldown_elapsed()
                else:
                    assert gate.cooling
                    gate.note_cooldown_elapsed()
        return ids, w, has_more, fires, pages, expands

    ids, w, has_more, fires, pages, expands = run_local_auto()
    assert pages == 2, f"初始 130 行 + 两页 70 行应到 200 行，实际 {pages}"
    assert has_more is False
    r = w.range(ids, "local")
    assert r.start == 0 and w.first == ids[0] == "c-0", f"本机应能自动展开到第一条，实际 {r} / {w.first}"
    assert w.follows_tail is True and r.stop == len(ids) == 200, "本机尾窗 hold 模型保持贴尾"
    assert fires == pages + expands
    print(f"PASS local auto chain: {pages} auto page fetches + {expands} auto-expands -> hasMore=false, reaches ids[0]")

    # 24) 源码不变量（build 135）：阻断提示彻底移除 / 新闸门不要求 settled 或新手势 / armed 仅真实拖动产生 /
    #     fire 只进冷却不解除武装 / 远程自动续页自动展开、手动入口保留 / 锚定与 trim 调用仍在 / reset 与 isJumping 保留。
    root = Path(__file__).resolve().parents[2]
    mobile = root / "HarnessMobile"
    support_src = (mobile / "ChatTimelineSupport.swift").read_text(encoding="utf-8")
    window_src = (mobile / "ChatTimelineWindow.swift").read_text(encoding="utf-8")
    timeline_src = (mobile / "ChatView+Timeline.swift").read_text(encoding="utf-8")
    events_src = (mobile / "ChatView+TimelineEvents.swift").read_text(encoding="utf-8")
    jump_src = (mobile / "ChatView+HistoryJump.swift").read_text(encoding="utf-8")
    bar_src = (mobile / "RemoteHistoryPagingViews.swift").read_text(encoding="utf-8")

    # 1) 阻断式提示彻底移除（旧 hiddenHint / 「还有 N 条更早消息，继续上滑展开」）
    assert "hiddenHint" not in support_src and "hiddenHint" not in timeline_src
    assert "hiddenCount" not in support_src and "hiddenCount:" not in timeline_src
    assert "还有 N 条" not in support_src and "继续上滑展开" not in support_src
    assert "还有 N 条" not in bar_src and "继续上滑展开" not in bar_src
    assert "还有 N 条" not in timeline_src

    # 2) 新闸门：armed 只由真实拖动产生；fire 不解除武装、只进入冷却；不要求 settled
    gate_start = window_src.index("internal struct ChatOlderLoadGate")
    gate_end = window_src.index("/// 按 Fish Pocket")
    gate_src = window_src[gate_start:gate_end]
    assert "private(set) var armed = false" in gate_src
    assert "private(set) var cooling = false" in gate_src
    assert "settled" not in gate_src, "新闸门不再有 settled（不再要求 .idle）"
    assert gate_src.count("armed = true") == 1, "armed 只能在 notePhase(interacting:) 一处置真"
    assert "mutating func notePhase(interacting: Bool, decelerating: Bool)" in gate_src
    assert "if interacting {" in gate_src and "} else if !decelerating {" in gate_src
    near_body = gate_src[gate_src.index("mutating func setNear"):gate_src.index("func canFire")]
    assert "armed" not in near_body, "setNear 只登记 near，不得武装"
    can_fire_body = gate_src[gate_src.index("func canFire"):gate_src.index("mutating func takeFire")]
    assert "near && armed && !cooling && !isJumping && !isLoading && !hasError" in can_fire_body
    take_fire_body = gate_src[gate_src.index("mutating func takeFire"):]
    assert "cooling = true" in take_fire_body and "armed =" not in take_fire_body, \
        "takeFire 只进入冷却、不解除武装（连续触发靠冷却而非新手势）"
    assert "armed = true" not in support_src and "armed = true" not in timeline_src, \
        "触发器/时间线不得直接置 armed（只能由 scroll 相位驱动）"

    # 3) 视口：相位（interacting/decelerating）驱动 + 160ms 短冷却定时器发布 olderGate 续上连续触发
    assert "func noteScrollPhase(interacting: Bool, decelerating: Bool)" in window_src
    assert "gate.notePhase(interacting: interacting, decelerating: decelerating)" in window_src
    assert "private static let olderCooldown: Duration = .milliseconds(160)" in window_src
    take_fire_vp = window_src[window_src.index("func takeOlderFire"):window_src.index("/// 短冷却结束：清 cooling")]
    assert "gate.takeFire(isJumping: isJumping, isLoading: isLoading, hasError: hasError)" in take_fire_vp
    assert "scheduleOlderCooldownEnd()" in take_fire_vp
    assert "gate.noteCooldownElapsed()" in window_src
    assert "if gate != self.olderGate { self.olderGate = gate }" in window_src
    assert "olderCooldownTask?.cancel()" in window_src
    assert "func resetOlderGate()" in window_src

    # 4) 触发器：不要求 settled / 不要求新手势；near+armed+冷却+状态就绪即触发；冷却后短布局稳定拍
    load_trigger = support_src[support_src.index("internal struct ChatLoadOlderTrigger"):
                               support_src.index("internal struct ChatAutoOlderPageTrigger")]
    auto_trigger = support_src[support_src.index("internal struct ChatAutoOlderPageTrigger"):
                               support_src.index("internal struct ChatWindowMoreTrigger")]
    for trigger_src, name in ((load_trigger, "ChatLoadOlderTrigger"), (auto_trigger, "ChatAutoOlderPageTrigger")):
        key_block = trigger_src[trigger_src.index("private var fireKey"):trigger_src.index("var body")]
        assert "gate.near, gate.armed, !gate.cooling" in key_block, f"{name} fireKey 需 near+armed+冷却门"
        assert "settled" not in key_block, f"{name} 不再要求 settled / .idle"
        assert "gate.near" in key_block and "!isJumping" in key_block
        assert "Task.sleep(for: .milliseconds(40))" in trigger_src, f"{name} 冷却后短布局稳定拍"
        assert "viewport.takeOlderFire(" in trigger_src
        assert "Task { @MainActor in" in trigger_src, f"{name} 非结构化 Task 防取消"
        assert "guard !fireKey.isEmpty else { return }" in trigger_src
    assert "!gate.cooling" in auto_trigger and "!gate.cooling" in load_trigger

    # 5) 远程自动续页：自动入口不清闸门；成功后自动展开 + 还原锚点；手动入口保留
    assert "internal func beginRemoteOlderLoad(automatic: Bool = false)" in jump_src
    begin_block = jump_src[jump_src.index("internal func beginRemoteOlderLoad"):
                           jump_src.index("@MainActor\n    private func applyRemoteAnchorScroll")]
    assert "if !automatic { timeline.resetOlderGate() }" in begin_block
    assert "await store.loadOlderHistory()" in begin_block
    assert "expandOlderWindow(to: ChatTimelineWindow.back(from: anchorIndex), in: freshIDs, anchorID: anchorID)" in begin_block
    assert "timeline.restoreAnchor(id: anchorID, screenY: anchorY)" in begin_block
    assert "timeline.compensateGrowthFrom(expectedHeight)" in begin_block
    assert begin_block.index("expandOlderWindow(") < begin_block.index("timeline.restoreAnchor("), \
        "取页成功后先自动展开、再收敛锚行残差"
    assert begin_block.index("expandOlderWindow(") < begin_block.index("await Task.yield()"), \
        "先展开（start>0 让自动续页触发器卸载）再让布局一拍，避免同页抢跑第二页"
    assert jump_src.count("resetOlderGate()") == 3, "reset 只允许在手动翻页 + 跳转开始/结束"
    assert "onTrigger: { beginRemoteOlderLoad() }" in jump_src, "下拉手动入口保留"
    assert "load: { beginRemoteOlderLoad(automatic: true) }" in timeline_src
    auto_idx = timeline_src.index("ChatAutoOlderPageTrigger(viewport: timeline,")
    auto_guard = timeline_src[max(0, auto_idx - 700):auto_idx]
    assert "store.hasMoreHistory" in auto_guard and "!store.isLoadingOlderHistory" in auto_guard
    assert "(store.olderHistoryError?.isEmpty ?? true)" in auto_guard, "出错后不渲染自动续页触发器（不风暴）"
    assert "onLoad: { beginRemoteOlderLoad() }" in timeline_src, "顶部小按钮手动入口保留"

    # 6) 连续展开/裁剪/锚定调用仍在；窗口有界常量不变；相位传参
    assert "static let part = 16" in window_src and "static let maxRows = 48" in window_src
    assert "func expandUp(to index: Int, in ids: [String], session: String, force: Bool = false, anchorID: String? = nil)" in window_src
    assert "anchoredAbove(anchorID: anchorID ?? window.first)" in window_src
    assert "timeline.expandUp(to: index, in: ids, session: sessionKey, force: true, anchorID: anchorID)" in timeline_src
    assert "timeline.trimTailIfNeeded(in: fresh.ids, session: sessionKey)" in timeline_src
    assert "expandOlderWindow(to: above, in: ids, anchorID: anchorID)" in timeline_src
    assert "let current = timeline.window.start(in: ids, session: sessionKey)" in timeline_src
    assert "guard index < current else { return }" in timeline_src, "陈旧回调不得把窗口缩回去（只向上展开）"
    assert "timeline.anchoredAbove(anchorID: anchorID ?? ids[start])" in timeline_src
    assert "timeline.noteScrollPhase(interacting: newPhase == .interacting," in timeline_src
    assert "decelerating: newPhase == .decelerating)" in timeline_src
    assert "expandOlderWindow(to: ChatTimelineWindow.back(from: start), in: ids)" in timeline_src

    # 7) 非手势不加载：切会话 / 跳转开始结束 reset；isJumping 短路
    assert "timeline.resetOlderGate()" in events_src
    assert jump_src.count("timeline.resetOlderGate()") == 3
    assert "isJumping: isJumping" in load_trigger and "isJumping: isJumping" in auto_trigger

    # 8) 轻量 spinner + 错误卡/重试保留 + 到最早很轻；不再有旧的整行加载文案
    for src, name in ((support_src, "ChatTimelineSupport"), (bar_src, "RemoteHistoryPagingViews")):
        assert 'Text("正在加载更早的消息…")' not in src, f"{name} 仍有整行加载文案"
        assert "HMOlderLoadingRow()" in src
    assert "internal struct HMOlderLoadingRow" in support_src
    loading_row = support_src[support_src.index("internal struct HMOlderLoadingRow"):
                              support_src.index("internal struct ChatLoadOlderTrigger")]
    assert "ProgressView()" in loading_row and "minHeight: 36" in loading_row
    assert "errorCard" in bar_src and "olderErrorCard" in support_src
    assert "重试" in bar_src and "重试" in support_src
    assert 'Text("已经到最早了")' in bar_src
    assert "loadButton" in bar_src and "onLoad" in bar_src
    assert "ChatRemotePullOlderModifier(enabled: canExplicitlyLoadOlder(in: snapshot.ids)," in jump_src

    # 9) 行数上限（<=1200）
    for src, name in ((support_src, "ChatTimelineSupport"), (window_src, "ChatTimelineWindow"),
                      (timeline_src, "ChatView+Timeline"), (jump_src, "ChatView+HistoryJump"),
                      (bar_src, "RemoteHistoryPagingViews")):
        assert len(src.splitlines()) <= 1200, f"{name} 超过 1200 行: {len(src.splitlines())}"
    assert "isJumping" in timeline_src and "isJumpScrolling" in timeline_src
    print("PASS source invariants: continuous auto-expand + auto page + no blocking hint + anchor/trim kept")

    print("ALL TIMELINE WINDOW REPLAY CHECKS PASSED")


if __name__ == "__main__":
    main()
