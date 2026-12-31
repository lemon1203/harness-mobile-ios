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

    # ------------------------------------------------------------------
    # 以下为 build 123 新增：上行加载统一闸门 / 锚点残差收敛 / 冷启动贴底
    # （镜像 ChatTimelineWindow.swift 的 ChatOlderLoadGate 与 convergeAnchor）
    # ------------------------------------------------------------------

    class OlderLoadGate:
        """镜像 ChatOlderLoadGate：near 只登记（false→true / true→false 都不武装）；
        只有新一次手指拖动（begin_gesture / .interacting）才武装；仅 idle 视为停稳；
        take_fire 消费一次武装。"""

        def __init__(self) -> None:
            self.near = False
            self.armed = False
            self.settled = True

        def reset(self) -> None:
            # 不清 near（与 Swift 版一致）：已挂载触发器在下一次几何变化前仍能读到 near。
            self.armed = False
            self.settled = True

        def begin_gesture(self) -> None:
            self.armed = True
            self.settled = False

        def set_settled(self, idle: bool) -> None:
            self.settled = idle

        def set_near(self, value: bool) -> None:
            self.near = value

        def can_fire(self, jumping=False, loading=False, error=False) -> bool:
            return (self.near and self.armed and self.settled
                    and not jumping and not loading and not error)

        def take_fire(self, jumping=False, loading=False, error=False) -> bool:
            if not self.can_fire(jumping, loading, error):
                return False
            self.armed = False
            return True

        def phase(self, name: str) -> None:
            if name == "interacting":
                self.begin_gesture()
            else:
                self.set_settled(name == "idle")

    # 11) 闸门状态机：挂载/首屏 near 天生 true 不自动加载；一手势最多一段；内容键变化不重置闸门。
    g = OlderLoadGate()
    g.set_near(True)                       # 挂载：触发器就在 lead 屏内（短尾窗/focus 窗口）
    assert g.settled is True
    assert g.take_fire() is False, "near false→true 不得自动武装（挂载首帧不自动展开）"
    for _ in range(50):                    # 内容键变化（prepend 后 baseKey 变）只重启 task，不武装
        assert g.take_fire() is False
    g.phase("interacting")                 # 用户手指开始拖动 → 武装
    assert g.take_fire() is False, "拖动过程中（非 idle）不得触发"
    g.phase("decelerating")
    assert g.take_fire() is False, "惯性中（非 idle）不得触发"
    g.phase("idle")
    assert g.take_fire() is True, "一次手势停稳后应触发一段"
    assert g.take_fire() is False, "触发后立即解除武装，不能 80/300ms 自动续载"
    # prepend 完成：内容键（ids.first / firstDrawnID）变化，near 仍为 true、仍 idle
    for _ in range(200):
        assert g.take_fire() is False, "prepend 后即使触发器仍在 lead 屏内也不得自动连翻"
    print("PASS older-load gate: one fire per gesture, content-key change never re-arms")

    # 12) 连续多次手势逐段加载，最终能到达最早（hasMore=false 才停）；期间 IS/loading/error 阻断。
    # 每次「新拖动 → idle」最多加载一次，直到 remaining == 0；loading/error/jumping 只阻断不消费武装。
    g = OlderLoadGate()
    g.set_near(True)
    g.phase("interacting")
    assert g.take_fire(loading=True) is False and g.armed is True, "loading 阻断但不得消费武装"
    assert g.take_fire(error=True) is False and g.armed is True, "error 阻断且不自动重试"
    assert g.take_fire(jumping=True) is False and g.armed is True, "isJumping 阻断且不消费武装"
    g.reset()
    g.set_near(True)
    assert g.take_fire() is False, "reset 后须新拖动"
    remaining = 5
    gestures = 0
    while remaining > 0:
        gestures += 1
        g.phase("interacting")
        assert not g.can_fire()
        g.phase("idle")
        fired = 0
        while g.take_fire():
            fired += 1
            remaining -= 1
        assert fired == 1, f"一次手势只能加载一段/一页，实际 {fired}"
        assert gestures < 20
    assert gestures == 5 and remaining == 0
    print("PASS older-load gate: repeated gestures load page by page until hasMore=false")

    # 13) near 只登记、不武装（P2-1）：触发器被顶出 lead 屏外再回来 / 卸载重挂（near false→true 抖动）
    #     都不得在无新手势时自动加载；必须新一次手指拖动（.interacting）→ idle 才触发。
    g = OlderLoadGate()
    g.set_near(True)
    g.phase("interacting"); g.phase("idle")
    assert g.take_fire() is True
    # 用户继续上滑：触发器被顶出 lead 屏外（上一手势的 armed 已消费）；停稳时不在 near 区 → 不触发
    g.phase("interacting")
    g.set_near(False)
    g.phase("decelerating"); g.phase("idle")
    assert g.take_fire() is False, "触发器在 near 区外不得触发"
    # 再次靠近：新的一次拖动（.interacting 武装）→ idle 才触发
    g.phase("interacting")
    g.set_near(True)
    g.phase("decelerating")
    assert g.take_fire() is False, "拖动过程中（非 idle）不得触发"
    g.phase("idle")
    assert g.take_fire() is True, "新上滑手势停稳后才加载下一段"
    assert g.armed is False
    # near 只登记：触发器卸载/替换（start==0 ↔ start>0 互换）的 false→true 抖动不武装、不自动翻页
    for _ in range(5):
        g.set_near(False); g.set_near(True)
        assert g.take_fire() is False, "触发器替换/几何抖动不得在无新手势时自动触发下一页"
    # 新手势在 near 区外（armed 被消费后）：离开 near 不重新武装，回到 near 仍须新拖动
    g2 = OlderLoadGate()
    g2.set_near(True)
    g2.phase("interacting"); g2.phase("idle")
    assert g2.take_fire() is True and g2.armed is False
    g2.set_near(False)
    assert g2.armed is False, "setNear(false) 不得自动武装"
    g2.set_near(True)
    assert g2.take_fire() is False
    g2.phase("interacting"); g2.phase("idle")
    assert g2.take_fire() is True
    print("PASS older-load gate: near only records; no arming without a new drag")

    # 14) 切会话 / 轮次跳转开始与结束 reset：不武装，必须等用户新的上滑手势。
    g = OlderLoadGate()
    g.set_near(True)
    g.phase("interacting"); g.phase("idle")
    g.reset()
    g.set_near(True)
    assert g.take_fire() is False, "reset 后 near=true 不得自动加载"
    g.phase("interacting"); g.phase("idle")
    assert g.take_fire() is True
    # 远程 start==0 自动翻页共用同一闸门：翻页后 armed 已消费，不再自动翻第二页
    assert g.take_fire() is False
    g.phase("interacting"); g.phase("idle")
    assert g.take_fire() is True, "远程新页到顶后仍需一次新手势才自动翻下一页"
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

    print("ALL TIMELINE WINDOW REPLAY CHECKS PASSED")


if __name__ == "__main__":
    main()
