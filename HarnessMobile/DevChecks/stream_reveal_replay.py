#!/usr/bin/env python3
"""跨块全局揭示队列回放（build 125，无 Xcode 环境验证「整条流式消息顺序揭示」模型；build 134 起全程匀速）。

镜像 HarnessMobile/HMStreamReveal.swift 的 HMStreamRevealQueue + HMStreamRevealPolicy：
- 所有可揭示单元（prose / 列表每行 / 引用）共享一条全局字符流；原子单元（代码 / 表格 / 分隔线）
  在游标轮到（revealed >= startOffset）时整块出现；
- 流式中新块到达只增长 received，已揭示进度保留（旧块不再 snap）；
- build 134：流式与收尾排水全程固定 baseRate=18 字符/秒（不做 backlog/elapsed 追赶加速、排水不冲 60）；
  硬约束单次 advance 最多揭示 1 个字符（maxCharsPerFrame=1、carry 封顶 <1），掉帧/低帧率宁可慢也不跳；
- reduceMotion / 非尾条 / 历史 / 消息身份变化 / 极端积压 → 全文立即对齐。

build 130 起另核对 P0-C：首帧解析时机（缓存 / 增量 / 短文本同步，冷长文本占位 + 后台解析）
与揭示队列的协调——流式追加只要可增量就同步续解析、当期进入 reveal plan（不等后台）；
后台结果只写 asyncBlocks（text 完全一致才用），body 的 reveal sync 仍与当期 blocks 同拍；
并静态核对 MarkdownView / HMStreamReveal / MessageBubble / HMMarkdownParser / HMMarkdownBlockCache 接入与行数硬上限。
"""
from __future__ import annotations

import os

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
HM = os.path.join(ROOT, "HarnessMobile")

STEP = 1.0 / 30.0
MAX_FILE_LINES = 1200


# ---------- 镜像 HMStreamRevealPolicy ----------

class Policy:
    base_rate = 18.0
    max_chars_per_frame = 1
    max_carry = 0.999
    max_step = 0.1
    resume_gap = 0.5
    hard_backlog_limit = 20000
    hard_lag = 600.0

    def __init__(self) -> None:
        self.message_id: str | None = None
        self.received = 0
        self.revealed = 0
        self.phase = "idle"
        self.backlog_since = 0.0
        self.last_tick = 0.0
        self.drain_rate = 0.0
        self.drain_since = 0.0
        self.carry = 0.0

    def update(self, received: int, message_id: str, is_streaming: bool, reduce_motion: bool) -> int:
        clamped = max(0, received)
        if message_id != self.message_id:
            first = self.message_id is None
            self.message_id = message_id
            self.received = clamped
            self.phase = "idle"
            self.backlog_since = 0.0
            self.last_tick = 0.0
            self.carry = 0.0
            self.drain_rate = 0.0
            self.drain_since = 0.0
            if first and is_streaming and not reduce_motion:
                # build 128：首帧一律从 0 逐字；旧 attach 尾 2 启发式会让大首包整段瞬现。
                self.revealed = 0
                self.phase = "streaming"
                return self.revealed
            self.revealed = clamped
        else:
            self.received = clamped
            if self.revealed > clamped:
                self.revealed = clamped
        if reduce_motion:
            self.revealed = clamped
            self.phase = "idle"
            self.backlog_since = 0.0
            self.carry = 0.0
            self.drain_rate = 0.0
            self.drain_since = 0.0
            return self.revealed
        if is_streaming:
            self.phase = "streaming"
            return self.revealed
        self.revealed = clamped
        self.phase = "idle"
        self.backlog_since = 0.0
        self.carry = 0.0
        self.drain_rate = 0.0
        self.drain_since = 0.0
        return self.revealed

    def restart(self, received: int, message_id: str) -> None:
        self.message_id = message_id
        self.received = max(0, received)
        self.revealed = 0
        self.phase = "streaming"
        self.backlog_since = 0.0
        self.last_tick = 0.0
        self.carry = 0.0
        self.drain_rate = 0.0
        self.drain_since = 0.0

    def finish(self, received: int, message_id: str, reduce_motion: bool) -> int:
        clamped = max(0, received)
        if message_id != self.message_id:
            self.message_id = message_id
            self.received = clamped
            self.revealed = clamped
            self.phase = "idle"
            self.backlog_since = 0.0
            self.last_tick = 0.0
            self.carry = 0.0
            self.drain_rate = 0.0
            self.drain_since = 0.0
            return self.revealed
        self.received = clamped
        if self.revealed > clamped:
            self.revealed = clamped
        if reduce_motion or self.revealed >= clamped:
            self.revealed = clamped
            self.phase = "idle"
            self.backlog_since = 0.0
            self.carry = 0.0
            self.drain_rate = 0.0
            self.drain_since = 0.0
            return self.revealed
        if self.phase != "draining":
            self.phase = "draining"
            self.drain_since = 0.0
            # build 134：全程匀速——排水速率固定等于 base_rate，不按积压定速、不冲 60。
            self.drain_rate = self.base_rate
        return self.revealed

    def snap(self, received: int, message_id: str) -> None:
        self.message_id = message_id
        self.received = max(0, received)
        self.revealed = self.received
        self.phase = "idle"
        self.backlog_since = 0.0
        self.last_tick = 0.0
        self.carry = 0.0
        self.drain_rate = 0.0
        self.drain_since = 0.0

    def reanchor(self, revealed: int) -> None:
        clamped = min(self.received, max(0, revealed))
        if clamped == self.revealed:
            return
        self.revealed = clamped
        self.carry = 0.0
        if self.revealed >= self.received:
            self.backlog_since = 0.0
            if self.phase == "draining":
                self.phase = "idle"
                self.drain_rate = 0.0
                self.drain_since = 0.0

    def advance(self, now: float) -> int:
        if self.phase == "idle":
            return self.revealed
        if not self.received > self.revealed:
            self.backlog_since = 0.0
            self.carry = 0.0
            self.last_tick = now
            if self.phase == "draining":
                self.phase = "idle"
                self.drain_rate = 0.0
                self.drain_since = 0.0
            return self.revealed
        previous = self.last_tick
        self.last_tick = now
        if self.backlog_since == 0 or now < self.backlog_since:
            self.backlog_since = now
        if self.phase == "draining" and self.drain_since == 0:
            self.drain_since = now
        backlog = self.received - self.revealed
        if backlog > self.hard_backlog_limit or (
                self.phase == "draining" and self.drain_since > 0
                and now - self.drain_since > self.hard_lag):
            self.revealed = self.received
            self.backlog_since = 0.0
            self.carry = 0.0
            self.drain_rate = 0.0
            self.drain_since = 0.0
            self.phase = "idle"
            return self.revealed
        gap = now - previous
        dt = 0.0 if previous <= 0 or gap <= 0 else (0.0 if gap > self.resume_gap else min(gap, self.max_step))
        # build 134：全程匀速——流式与排水都按 base_rate，不再有 backlog / elapsed 追赶加速。
        rate = self.drain_rate if (self.phase == "draining" and self.drain_rate > 0) else self.base_rate
        amount = dt * rate + self.carry
        # 硬约束：单次 advance 最多揭示 max_chars_per_frame（1）个字符；carry 封顶 <1。
        whole = min(self.max_chars_per_frame, int(amount))
        self.carry = min(amount - whole, self.max_carry)
        if whole > 0:
            self.revealed = min(self.received, self.revealed + whole)
        if self.revealed >= self.received:
            self.backlog_since = 0.0
            self.carry = 0.0
            if self.phase == "draining":
                self.phase = "idle"
                self.drain_rate = 0.0
                self.drain_since = 0.0
        return self.revealed


# ---------- 镜像 HMStreamRevealQueue ----------

def unit(uid: str, chars: int) -> tuple[str, bool, int]:
    return (uid, True, max(0, chars))


def atom(uid: str) -> tuple[str, bool, int]:
    return (uid, False, 0)


class Queue:
    def __init__(self) -> None:
        self.units: list[tuple[str, bool, int]] = []
        self.start_offsets: list[int] = []
        self.index: dict[str, int] = {}
        self.total = 0
        self.policy = Policy()
        self.reveal_id = ""
        self.has_synced = False
        self.was_streaming = False

    def _rebuild(self) -> None:
        self.start_offsets = []
        self.index = {}
        offset = 0
        for i, (uid, revealable, chars) in enumerate(self.units):
            self.start_offsets.append(offset)
            self.index[uid] = i
            if revealable:
                offset += max(0, chars)
        self.total = offset

    @property
    def revealed(self) -> int:
        return self.policy.revealed

    @property
    def is_revealing(self) -> bool:
        return self.policy.revealed < self.total

    @property
    def is_draining(self) -> bool:
        return self.policy.phase == "draining"

    def active_unit_id(self) -> str | None:
        cursor = self.policy.revealed
        if cursor >= self.total:
            return None
        for i, (uid, revealable, chars) in enumerate(self.units):
            if revealable and chars > 0 and self.start_offsets[i] + chars > cursor:
                return uid
        return None

    def revealed_in_unit(self, uid: str) -> int:
        i = self.index.get(uid)
        if i is None:
            return 0
        _, revealable, chars = self.units[i]
        if not revealable:
            return 0
        return min(chars, max(0, self.policy.revealed - self.start_offsets[i]))

    def progress(self, uid: str) -> str:
        i = self.index.get(uid)
        if i is None:
            return "complete"
        _, revealable, chars = self.units[i]
        start = self.start_offsets[i]
        if not revealable:
            return "complete" if self.policy.revealed >= start else "hidden"
        if self.policy.revealed < start:
            return "hidden"
        if chars <= 0 or self.policy.revealed >= start + chars:
            return "complete"
        return "revealing"

    def current_anchor(self):
        """旧映射下最后一个已揭示字符所在的可揭示单元：(id, intra, start)；revealed == 0 → None。"""
        cursor = self.policy.revealed
        if cursor <= 0:
            return None
        anchor = None
        for i, (uid, revealable, chars) in enumerate(self.units):
            if not revealable or chars <= 0:
                continue
            start = self.start_offsets[i]
            if start >= cursor:
                break
            anchor = (uid, min(chars, cursor - start), start)
        return anchor

    def mapped_revealed(self, anchor) -> int:
        if anchor is None:
            return 0
        uid, intra, start = anchor
        i = self.index.get(uid)
        if i is not None and self.units[i][1]:
            return self.start_offsets[i] + min(intra, self.units[i][2])
        return min(start, self.total)

    def sync(self, units: list[tuple[str, bool, int]], reveal_id: str, is_streaming: bool,
             reduce_motion: bool, is_tail: bool) -> None:
        replaced = (not self.has_synced) or reveal_id != self.reveal_id
        was_revealing = self.policy.revealed < self.total
        was_streaming = self.was_streaming
        anchor = None if replaced else self.current_anchor()
        self.units = list(units)
        self._rebuild()
        if replaced:
            self.reveal_id = reveal_id
            self.has_synced = True
            self.policy.update(self.total, reveal_id, is_streaming, reduce_motion)
            if reduce_motion or not is_tail:
                self.policy.snap(self.total, reveal_id)
            self.was_streaming = is_streaming
            return
        self.policy.reanchor(self.mapped_revealed(anchor))
        if reduce_motion or not is_tail:
            self.policy.snap(self.total, reveal_id)
        elif is_streaming:
            self.policy.update(self.total, reveal_id, True, False)
        elif was_revealing or was_streaming:
            self.policy.finish(self.total, reveal_id, False)
        else:
            self.policy.snap(self.total, reveal_id)
        self.was_streaming = self.was_streaming or is_streaming

    def advance(self, is_streaming: bool, now: float) -> int:
        if not self.has_synced:
            return self.policy.revealed
        if is_streaming:
            self.policy.update(self.total, self.reveal_id, True, False)
        else:
            self.policy.finish(self.total, self.reveal_id, False)
        return self.policy.advance(now)

    def snap_all(self) -> None:
        if not self.has_synced:
            return
        self.policy.snap(self.total, self.reveal_id)

    def restart(self) -> None:
        if not self.has_synced:
            return
        self.policy.restart(self.total, self.reveal_id)


def stream_sync(q: Queue, units, reveal_id="m1") -> None:
    q.sync(units, reveal_id, True, False, True)


def run_until(q: Queue, now: list[float], cond, is_streaming=True, max_frames=4000) -> int:
    frames = 0
    while not cond(q) and frames < max_frames:
        now[0] += STEP
        q.advance(is_streaming, now[0])
        frames += 1
    return frames


def main() -> None:
    # 1) 多 prose 段按顺序逐字揭示（旧块不再 snap、新段从 0 开始）
    q = Queue()
    stream_sync(q, [unit("prose-0", 8), unit("prose-2", 8)])
    assert q.revealed == 0 and q.active_unit_id() == "prose-0"
    assert q.progress("prose-0") == "revealing" and q.progress("prose-2") == "hidden"
    now = [100.0]
    assert q.advance(True, now[0]) == 0
    run_until(q, now, lambda x: x.revealed >= 8)
    assert q.revealed == 8 and q.progress("prose-0") == "complete"
    assert q.progress("prose-2") == "revealing" and q.active_unit_id() == "prose-2"
    assert q.revealed_in_unit("prose-2") == 0 and q.revealed_in_unit("prose-0") == 8
    now[0] += STEP
    q.advance(True, now[0])
    now[0] += STEP
    q.advance(True, now[0])
    assert 0 < q.revealed_in_unit("prose-2") < 8, "第二段应逐字而非整块"
    run_until(q, now, lambda x: x.revealed >= 16)
    assert q.revealed == 16 and q.active_unit_id() is None and not q.is_revealing
    print("PASS multi-prose sequential reveal: prose-0 types -> completes -> prose-2 types from 0 -> 16")

    # 2) 原子块（代码 / 表格 / 分隔线）游标轮到才出现
    q = Queue()
    stream_sync(q, [unit("prose-0", 6), atom("code-1"), atom("table-2"), unit("prose-3", 6), atom("rule-4")])
    for uid in ("code-1", "table-2", "prose-3", "rule-4"):
        assert q.progress(uid) == "hidden", uid
    now = [100.0]
    q.advance(True, now[0])
    run_until(q, now, lambda x: x.revealed >= 6)
    assert q.progress("prose-0") == "complete" and q.progress("code-1") == "complete"
    assert q.progress("table-2") == "complete" and q.progress("prose-3") == "revealing"
    assert q.progress("rule-4") == "hidden", "尾部原子块要等第二段 prose 打完"
    run_until(q, now, lambda x: x.revealed >= 12)
    assert q.progress("prose-3") == "complete" and q.progress("rule-4") == "complete"
    assert q.active_unit_id() is None and not q.is_revealing
    print("PASS atomic blocks (code/table/rule) appear only when the cursor reaches them")

    # 3) 列表逐行 + 引用
    q = Queue()
    stream_sync(q, [unit("list-0#0", 4), unit("list-0#1", 4), unit("quote-1", 4)])
    now = [100.0]
    q.advance(True, now[0])
    run_until(q, now, lambda x: x.revealed >= 4)
    assert q.progress("list-0#0") == "complete" and q.progress("list-0#1") == "revealing"
    assert q.progress("quote-1") == "hidden"
    run_until(q, now, lambda x: x.revealed >= 8)
    assert q.progress("list-0#1") == "complete" and q.progress("quote-1") == "revealing"
    run_until(q, now, lambda x: x.revealed >= 12)
    assert q.progress("quote-1") == "complete" and q.active_unit_id() is None
    print("PASS list rows reveal one by one, then quote")

    # 4) 流式中新块到达：旧块不 snap、队列续上
    q = Queue()
    stream_sync(q, [unit("prose-0", 10)])
    now = [100.0]
    q.advance(True, now[0])
    run_until(q, now, lambda x: x.revealed >= 3)
    before = q.revealed
    assert 3 <= before < 10
    stream_sync(q, [unit("prose-0", 10), atom("code-1"), unit("prose-2", 10)])
    assert q.revealed == before, "新块到达不得回退 / snap 旧块"
    assert q.active_unit_id() == "prose-0"
    assert q.progress("code-1") == "hidden" and q.progress("prose-2") == "hidden"
    run_until(q, now, lambda x: x.revealed >= 10)
    assert q.progress("prose-0") == "complete" and q.progress("code-1") == "complete"
    assert q.progress("prose-2") == "revealing" and q.revealed < 20
    print("PASS new block mid-reveal: progress kept, queued behind current block")

    # 5) 生成结束：跨块排水，全程匀速 baseRate=18（不冲 60）、按顺序、每帧 ≤1 字、速率不重算
    q = Queue()
    units = [unit("prose-0", 20), atom("code-1"), unit("prose-2", 20), atom("table-3"), unit("prose-4", 20)]
    stream_sync(q, units)
    now = [100.0]
    q.advance(True, now[0])
    for _ in range(6):
        now[0] += STEP
        q.advance(True, now[0])
    before = q.revealed
    assert 0 < before < 20
    q.sync(units, "m1", False, False, True)
    assert q.is_draining and q.is_revealing
    assert abs(q.policy.drain_rate - Policy.base_rate) < 1e-9, "build 134：drainRate == baseRate"
    rate = q.policy.drain_rate
    assert rate == 18.0, f"排水不得冲 60（drainMaxRate 已删除），实际 {rate}"
    last, worst, frames, saw_order = before, 0, 0, False
    deltas = []
    while q.revealed < 60 and frames < 400:
        now[0] += STEP
        value = q.advance(False, now[0])
        deltas.append(value - last)
        worst = max(worst, value - last)
        last = value
        frames += 1
        if 20 <= q.revealed < 40:
            saw_order = (q.progress("prose-0") == "complete" and q.progress("code-1") == "complete"
                         and q.progress("prose-2") != "hidden" and q.progress("prose-4") == "hidden")
        if q.revealed < 60:
            assert abs(q.policy.drain_rate - rate) < 1e-9, "跨块排水不得重算速率"
    assert q.revealed == 60 and saw_order
    assert worst <= 1, f"排水 30fps 每帧最多 1 字（build 134 硬约束），实际 {worst}"
    assert all(d in (0, 1) for d in deltas), f"排水每帧 delta 必须 ∈ {{0,1}}：{deltas}"
    assert frames <= int((60 - before) / rate * 30.0) + 5, \
        f"排水应按 baseRate 18cps 匀速完成（不再按 drainTarget 3s 预算），实际 {frames} 帧"
    assert not q.is_revealing and not q.is_draining and q.active_unit_id() is None
    print(f"PASS finish drains across blocks in order at constant baseRate: rate={rate:.1f}/s, frames={frames}, max_step={worst}")

    # 6) 跨块 backlog：drainRate 恒为 baseRate（build 134 不再按全部未揭示字符总量提速）
    q = Queue()
    stream_sync(q, [unit("prose-0", 100)])
    now = [100.0]
    q.advance(True, now[0])
    for _ in range(2):
        now[0] += STEP
        q.advance(True, now[0])
    stream_sync(q, [unit("prose-0", 100), unit("prose-1", 104)])
    revealed = q.revealed
    assert 0 < revealed < 5
    q.sync([unit("prose-0", 100), unit("prose-1", 104)], "m1", False, False, True)
    drain_rate = q.policy.drain_rate
    assert abs(drain_rate - Policy.base_rate) < 1e-9, "drainRate 固定 baseRate，不按积压定速"
    assert drain_rate <= Policy.base_rate, "不得再有追赶加速段"
    # 全队列 204 字仍按 18cps 逐帧打完（无加速、无 snap）；单帧 ≤1 字、每帧 delta ∈ {0,1}。
    last, worst, frames, deltas = revealed, 0, 0, []
    while q.revealed < 204 and frames < 600:
        now[0] += STEP
        value = q.advance(False, now[0])
        deltas.append(value - last)
        worst = max(worst, value - last)
        last = value
        frames += 1
    assert q.revealed == 204 and worst <= 1, f"跨块 204 字排水每帧 ≤1，实际 worst={worst}"
    assert all(d in (0, 1) for d in deltas), "跨块排水每帧 delta 必须 ∈ {0,1}"
    assert frames >= int((204 - revealed) / Policy.base_rate * 30.0), "长积压按 18cps 匀速而非冲刺"
    print(f"PASS backlog drains at constant baseRate across blocks: drainRate={drain_rate:.1f}/s, frames={frames}")

    # 7) snap：reduceMotion / 非尾条 / 历史 / 消息切换 / 极端积压
    units = [unit("prose-0", 10), atom("code-1"), unit("prose-2", 10)]
    q = Queue()
    q.sync(units, "m1", True, True, True)
    assert q.revealed == 20 and not q.is_revealing
    assert q.progress("code-1") == "complete" and q.progress("prose-2") == "complete"

    q = Queue()
    stream_sync(q, units, "m2")
    now = [100.0]
    q.advance(True, now[0])
    for _ in range(3):
        now[0] += STEP
        q.advance(True, now[0])
    assert q.revealed < 20
    q.sync(units, "m2", True, False, False)
    assert q.revealed == 20 and not q.is_revealing

    q = Queue()
    stream_sync(q, units, "m3")
    now = [100.0]
    q.advance(True, now[0])
    q.snap_all()
    assert q.revealed == 20 and not q.is_revealing

    q = Queue()
    q.sync(units, "h1", False, False, True)
    assert q.revealed == 20 and not q.is_revealing

    q = Queue()
    stream_sync(q, units, "m4")
    now = [100.0]
    q.advance(True, now[0])
    for _ in range(4):
        now[0] += STEP
        q.advance(True, now[0])
    assert q.revealed < 20
    stream_sync(q, units, "m5")
    assert q.revealed == 20 and not q.is_revealing, "消息身份切换 → 全文立即对齐"

    q = Queue()
    stream_sync(q, [])
    assert q.revealed == 0
    stream_sync(q, [unit("prose-0", 15000), unit("prose-1", 10000)])
    assert q.revealed == 0
    assert q.advance(True, 100 + STEP) == 25000
    assert not q.is_revealing and q.active_unit_id() is None
    print("PASS snap semantics: reduceMotion / non-tail / history / message switch / 25k backlog guard")

    # 8) 首帧大文本不再 attach 瞬现：一律从 0 逐字（baseRate 18 + 每帧 ≤1 字 → 逐帧 ≤1 字、单调增长、非一次性全文）+ 短单段回归 + 空队列
    q = Queue()
    stream_sync(q, [unit("prose-0", 100), unit("prose-1", 100)])
    assert q.revealed == 0 and q.active_unit_id() == "prose-0"
    assert q.progress("prose-0") == "revealing" and q.progress("prose-1") == "hidden"
    now = [100.0]
    q.advance(True, now[0])
    values = []
    for _ in range(8):
        now[0] += STEP
        values.append(q.advance(True, now[0]))
    assert values[-1] > 0 and values[-1] < 200, values
    assert all(0 <= values[i + 1] - values[i] <= 1 for i in range(len(values) - 1)), values
    frames = run_until(q, now, lambda x: x.revealed >= 200)
    assert q.revealed == 200 and frames > 250, f"baseRate 18 下 200 字需约 333 帧逐帧推进，实际 {frames}"

    q = Queue()
    stream_sync(q, [unit("prose-0", 5)])
    now = [100.0]
    assert q.advance(True, now[0]) == 0
    values = []
    for _ in range(6):
        now[0] += STEP
        values.append(q.advance(True, now[0]))
    assert values[0] == 0 and values[1] == 1, f"短单段应保持既有逐字节奏: {values}"
    assert 0 < q.revealed <= 5

    q = Queue()
    q.sync([atom("code-0")], "m1", True, False, True)
    assert q.total == 0 and not q.is_revealing and q.progress("code-0") == "complete"
    assert q.active_unit_id() is None and q.progress("unknown") == "complete"
    q = Queue()
    stream_sync(q, [unit("prose-0", 0), unit("prose-1", 4)])
    assert q.progress("prose-0") == "complete", "空可揭示单元不阻塞游标"
    assert q.progress("prose-1") == "revealing" and q.active_unit_id() == "prose-1"
    assert q.revealed_in_unit("prose-1") == 0
    print("PASS first-observation typing from 0 (no attach snap), short single-paragraph typing, atomic-only / empty queue")

    # 8a2) 流式追平后收口与新增全文同批到达：wasStreaming → 排水逐字补齐，不 snap 整段（build 128）
    q = Queue()
    stream_sync(q, [unit("prose-0", 10)])
    now = [100.0]
    q.advance(True, now[0])
    run_until(q, now, lambda x: x.revealed >= 10)
    assert q.revealed == 10 and not q.is_revealing
    q.sync([unit("prose-0", 26)], "m1", False, False, True)
    assert q.revealed == 10, "收口同批新增文本不得 snap 成全文"
    assert q.is_draining and q.is_revealing
    assert abs(q.policy.drain_rate - Policy.base_rate) < 1e-9, "收口同批排水也必须 baseRate 18"
    last, worst, frames = q.revealed, 0, 0
    deltas = []
    while q.revealed < 26 and frames < 100:
        now[0] += STEP
        value = q.advance(False, now[0])
        deltas.append(value - last)
        worst = max(worst, value - last)
        last = value
        frames += 1
    assert q.revealed == 26 and worst <= 1 and frames >= 5
    assert all(d in (0, 1) for d in deltas), f"排水每帧 delta ∈ {{0,1}}：{deltas}"
    print(f"PASS caught-up stream + finish with new text drains per frame (max={worst}, frames={frames}) not snap")

    # 8a3) 两拍 body（旧 blocks 先非流式 sync 一次，再新 blocks sync）：粘性 was_streaming 保证第二拍仍排水不 snap。
    q = Queue()
    stream_sync(q, [unit("prose-0", 10)])
    now = [100.0]
    q.advance(True, now[0])
    run_until(q, now, lambda x: x.revealed >= 10)
    assert q.revealed == 10 and not q.is_revealing
    q.sync([unit("prose-0", 10)], "m1", False, False, True)   # 第 1 拍：旧 blocks，isStreaming=false
    assert not q.is_revealing
    q.sync([unit("prose-0", 26)], "m1", False, False, True)   # 第 2 拍：新 blocks 同批收口
    assert q.revealed == 10, "两拍 sync 第二拍不得 snap 全文"
    assert q.is_draining and q.is_revealing
    assert abs(q.policy.drain_rate - Policy.base_rate) < 1e-9, "两拍 sync 排水也必须 baseRate 18"
    last, worst, frames = q.revealed, 0, 0
    deltas = []
    while q.revealed < 26 and frames < 100:
        now[0] += STEP
        value = q.advance(False, now[0])
        deltas.append(value - last)
        worst = max(worst, value - last)
        last = value
        frames += 1
    assert q.revealed == 26 and worst <= 1 and frames >= 5
    assert all(d in (0, 1) for d in deltas), f"排水每帧 delta ∈ {{0,1}}：{deltas}"
    print("PASS two-beat sync (old units then new units, both non-streaming) drains instead of snap")

    # 8b) Markdown 重分类：游标锚定单元身份，新出现的单元从 0 开始（P2-1）
    q = Queue()
    stream_sync(q, [unit("prose-0", 7)])          # "Intro\n-" 解析为 7 字 prose
    now = [100.0]
    q.advance(True, now[0])
    run_until(q, now, lambda x: x.revealed >= 7)
    assert q.revealed == 7
    stream_sync(q, [unit("prose-0", 5), unit("list-1#0", 4)])   # "Intro\n- item"
    assert q.revealed == 5, f"新列表行不得继承旧游标多出的字数，实际 {q.revealed}"
    assert q.progress("prose-0") == "complete"
    assert q.progress("list-1#0") == "revealing"
    assert q.revealed_in_unit("list-1#0") == 0 and q.active_unit_id() == "list-1#0"
    run_until(q, now, lambda x: x.revealed_in_unit("list-1#0") >= 1)
    assert 0 < q.revealed_in_unit("list-1#0") < 4

    q = Queue()
    stream_sync(q, [unit("prose-0", 7), unit("prose-2", 4)])
    now = [100.0]
    q.advance(True, now[0])
    run_until(q, now, lambda x: x.revealed >= 9)   # 锚定在 prose-2（start 7, intra 2）
    stream_sync(q, [unit("prose-0", 7), unit("prose-2", 2), unit("list-3#0", 4)])
    assert q.revealed == 9, "锚定单元仍在：保留单元内进度并贴到新长度"
    assert q.progress("prose-2") == "complete" and q.revealed_in_unit("list-3#0") == 0
    stream_sync(q, [unit("prose-0", 7), unit("prose-2", 1), unit("list-3#0", 4)])
    assert q.revealed == 8, "锚定单元缩短：贴到新单元尾（7+1），不溢出给下一单元"
    assert q.progress("prose-2") == "complete" and q.progress("list-3#0") == "revealing"
    assert q.revealed_in_unit("list-3#0") == 0

    q = Queue()
    stream_sync(q, [unit("prose-0", 5), unit("prose-2", 10)])
    now = [100.0]
    q.advance(True, now[0])
    run_until(q, now, lambda x: x.revealed >= 8)
    stream_sync(q, [unit("prose-0", 5), atom("table-2")])   # prose-2 重分类为表格，锚定单元消失
    assert q.revealed == 5, "锚定单元被替换：回落旧锚点前缀，不把已揭示字数带给新单元"
    assert q.progress("prose-0") == "complete" and q.progress("table-2") == "complete"
    assert not q.is_revealing and q.active_unit_id() is None
    print("PASS markdown reclassification anchors cursor to unit identity (new units start at 0)")

    # 8c) 0 字可揭示单元：游标到达前必须 hidden，到达后才 complete（P2-2）
    q = Queue()
    stream_sync(q, [unit("prose-0", 4), unit("prose-1", 0), unit("prose-2", 4)])
    assert q.progress("prose-0") == "revealing"
    assert q.progress("prose-1") == "hidden", "0 字单元不得在游标到达前提前渲染"
    assert q.progress("prose-2") == "hidden"
    now = [100.0]
    q.advance(True, now[0])
    run_until(q, now, lambda x: x.revealed >= 4)
    assert q.progress("prose-0") == "complete"
    assert q.progress("prose-1") == "complete"
    assert q.progress("prose-2") == "revealing" and q.active_unit_id() == "prose-2"
    assert q.revealed_in_unit("prose-2") == 0
    print("PASS zero-length revealable unit stays hidden until the cursor reaches its start")

    # 8d) build 134：全程匀速（baseRate 18）+ 硬约束每帧最多 1 字；快流/低帧率/长流排水均不跳。
    #     100cps 快流：66 次 flush（7–8 字/75ms）期间每帧 delta ∈ {0,1}，不因积压加速。
    p = Policy()
    p.update(0, "m1", True, False)
    now = 100.0
    p.advance(now)
    received, last, worst, stream_deltas = 0, 0, 0, []
    for flush in range(66):
        received += 8 if flush % 2 == 0 else 7
        p.update(received, "m1", True, False)
        for _ in range(3 if flush % 2 == 0 else 2):
            now += STEP
            value = p.advance(now)
            stream_deltas.append(value - last)
            worst = max(worst, value - last)
            last = value
    assert received == 495 and p.revealed == 98, (received, p.revealed)
    assert worst <= 1 and all(d in (0, 1) for d in stream_deltas), "流式每帧 delta 必须 ∈ {0,1}"
    # 生成结束：排水同样 baseRate 18、每帧 delta ∈ {0,1}，不冲 60。
    p.finish(received, "m1", False)
    assert p.phase == "draining" and p.drain_rate == 18.0, p.drain_rate
    drain_deltas, drain_frames = [], 0
    while p.revealed < received and drain_frames < 800:
        now += STEP
        value = p.advance(now)
        drain_deltas.append(value - last)
        last = value
        drain_frames += 1
    assert p.revealed == 495 and p.phase == "idle"
    assert drain_frames == 661, f"397 字积压按 18cps 匀速应约 661 帧，实际 {drain_frames}"
    assert all(d in (0, 1) for d in drain_deltas), "排水每帧 delta 必须 ∈ {0,1}"
    # 低帧率（0.12s/帧，dt 封顶 maxStep=0.1s）：每帧恰好 1 字，carry 封顶 <1 不补吐 2 字。
    p = Policy()
    p.update(10, "m1", True, False)
    now = 100.0
    p.advance(now)
    low_values = []
    for _ in range(6):
        now += 0.12
        low_values.append(p.advance(now))
    assert low_values == [1, 2, 3, 4, 5, 6], f"低帧率每帧恰好 1 字：{low_values}"
    # 长流（约 100cps × 130s）：流式全程每帧 ≤1 字、不因 elapsed 加速、不因 hardLag 硬截；
    # 排水按 18cps 打 10661 字 ≈ 592s < hardLag 600s，全程不提前 snap。
    p = Policy()
    p.update(0, "m1", True, False)
    now = 100.0
    p.advance(now)
    received, last, worst = 0, 0, 0
    for frame in range(130 * 30):
        received += 4 if frame % 3 == 2 else 3
        p.update(received, "m1", True, False)
        now += STEP
        value = p.advance(now)
        worst = max(worst, value - last)
        last = value
    assert received == 13000 and p.revealed == 2339, (received, p.revealed)
    assert worst <= 1 and p.phase == "streaming", "流式全程每帧 ≤1 字，不因 elapsed 加速/硬截"
    p.finish(received, "m1", False)
    assert p.drain_rate == 18.0
    last, worst_drain, snapped, frames = p.revealed, 0, False, 0
    while p.revealed < received and frames < 25000:
        now += STEP
        value = p.advance(now)
        delta = value - last
        if delta > 1:
            snapped = True
        else:
            worst_drain = max(worst_drain, delta)
        last = value
        frames += 1
    assert p.revealed == 13000 and p.phase == "idle"
    assert not snapped, "10661 字积压按 18cps 排水约 592s < hardLag 600s，不应提前 snap"
    assert worst_drain <= 1 and frames == 17767, (worst_drain, frames)
    assert frames < int(Policy.hard_lag * 30.0), "在 hardLag 600s 兜底之前自然排完"
    print(f"PASS build 134 constant speed: stream deltas in {{0,1}}, drainRate=baseRate=18, "
          f"fast drain {drain_frames}f, low-fps {low_values}, long drain {frames}f (< hardLag 600s, no snap)")

    # 9) 源码不变量：三处接入 + 行数上限
    reveal_src = open(os.path.join(HM, "HMStreamReveal.swift"), encoding="utf-8").read()
    view_src = open(os.path.join(HM, "MarkdownView.swift"), encoding="utf-8").read()
    bubble_src = open(os.path.join(HM, "MessageBubble.swift"), encoding="utf-8").read()
    timeline_src = open(os.path.join(HM, "ChatView+Timeline.swift"), encoding="utf-8").read()
    for path, src in (("MarkdownView.swift", view_src), ("HMStreamReveal.swift", reveal_src)):
        lines = len(src.splitlines())
        assert lines <= MAX_FILE_LINES, f"{path} {lines} 行超过 {MAX_FILE_LINES} 上限"
    for token in ("struct HMStreamRevealQueue", "enum HMStreamRevealUnitProgress",
                  "case hidden", "case revealing", "case complete",
                  "var activeUnitID: String?", "mutating func sync(units",
                  "mutating func advance(isStreaming: Bool, now: TimeInterval)",
                  "mutating func snapAll()", "func progress(of unitID: String)",
                  "func noteDisappear(unitID", "queue.snapAll()",
                  "mutating func reanchor(revealed", "private func currentAnchor()",
                  "private func mappedRevealed", "func consumeSettledEdge()",
                  "settledEdge = true", "if policy.revealed < start { return .hidden }",
                  "\n    func snapAll() {", "box.snapAll()"):
        assert token in reveal_src, f"HMStreamReveal.swift 缺少 {token}"
    for token in ("revealBox.sync(units: plan.units", "private func revealSnapshot",
                  "HMStreamRevealUnit(id:", "onRevealSettled: (() -> Void)? = nil",
                  "notifySettledIfNeeded", "progress[entry.id] != .hidden",
                  "progress[unitID] != .hidden", "case .table, .code, .rule:",
                  "return RevealSnapshot(revealing: false, progress: [:])",
                  "if revealBox.consumeSettledEdge() { notifySettledIfNeeded() }",
                  ".onChange(of: reduceMotion) { _, _ in notifySettledIfNeeded() }",
                  ".onChange(of: streamTailMessageID) { _, _ in notifySettledIfNeeded() }"):
        assert token in view_src, f"MarkdownView.swift 缺少 {token}"
    assert "items.last(where: { $0.item.isRevealable })" not in view_src, "旧的「只追最后一个可揭示块」逻辑应已移除"
    assert "revealTargetID" not in view_src
    for token in ("@State private var revealSettled: Bool",
                  "_revealSettled = State(initialValue: !isStreaming)",
                  "onRevealSettled: { revealSettled = true }",
                  "if !isStreaming {", "Group {",
                  ".opacity(revealSettled ? 1 : 0)",
                  ".allowsHitTesting(revealSettled)",
                  ".accessibilityHidden(!revealSettled)"):
        assert token in bubble_src, f"MessageBubble.swift 缺少 {token}"
    assert "if !isStreaming, revealSettled {" not in bubble_src, "footer 改为从完成帧起占真实行高、opacity 门控"
    group_idx = bubble_src.index("Group {")
    gate_idx = bubble_src.index(".opacity(revealSettled ? 1 : 0)")
    assert bubble_src.index("if !isStreaming {") < group_idx
    assert group_idx < bubble_src.index("officialFooterRow(footer)") < gate_idx
    assert group_idx < bubble_src.index("copyOnlyRow") < gate_idx
    # completionAddsTrailingReplacement 的假设：完成帧 footer 容器已占真实高度（不再等 settle 才长出来）
    assert "private func completionAddsTrailingReplacement" in timeline_src
    assert "completionAddsTrailingReplacement(snapshot)" in timeline_src
    # 9b) 布局机制不变量（build 127）：揭示分支只布局已揭示前缀，未揭示文本不再占位。
    assert "Text(box.prefix(of: attributed, revealed: revealed))" in reveal_src, \
        "揭示分支必须按 revealed 取前缀 Text"
    assert ".textRenderer(" not in reveal_src, \
        "揭示分支不得再用全文 Text + TextRenderer 只画前缀 glyph（未揭示文本会预占空白）"
    for dead in ("HMStreamFrontierRenderer", "HMStreamChunkedText", "HMStreamLineHold",
                 "HMStreamRevealChunk", "held()"):
        assert dead not in reveal_src, f"HMStreamReveal.swift 仍残留旧全文布局实现 {dead}"
    for token in ("enum HMStreamRevealPrefix",
                  "static func length(revealed: Int, total: Int) -> Int",
                  "final class HMStreamRevealPrefixCache",
                  "private let prefixCache = HMStreamRevealPrefixCache()",
                  "if boundaries.isEmpty || text != attributed",
                  "func prefix(of attributed: AttributedString, revealed: Int) -> AttributedString",
                  "return AttributedString(text[text.startIndex..<boundaries[clamped]])",
                  "func prefix(of attributed: AttributedString, revealed: Int) -> AttributedString {\n"
                  "        prefixCache.prefix(of: attributed, revealed: revealed)"):
        assert token in reveal_src, f"HMStreamReveal.swift 缺少前缀布局实现 {token}"
    assert reveal_src.count("Text(attributed)") == 1, \
        "全文 Text(attributed) 只能出现在 reveal == nil 的普通分支"
    assert "} else {\n            Text(attributed)\n                .lineSpacing(lineSpacing)" in reveal_src, \
        "reveal == nil / 已完成分支继续走普通 Text(attributed)"
    prose_src = reveal_src[reveal_src.index("struct HMStreamRevealProse"):]
    for token in ("TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !running))",
                  "Text(box.prefix(of: attributed, revealed: revealed))",
                  ".lineSpacing(lineSpacing)",
                  ".fixedSize(horizontal: false, vertical: true)",
                  ".frame(maxWidth: .infinity, alignment: .leading)",
                  ".textSelection(.disabled)",
                  "box.frame(unitID: proseKey",
                  "box.notifyFinishedOnce(onFinished)"):
        assert token in prose_src, f"HMStreamRevealProse 缺少 {token}"
    assert "holdFont" not in view_src and ".textRenderer" not in view_src, \
        "MarkdownView 不再给揭示分支传全文 TextRenderer / hold 字体"
    assert view_src.count("HMStreamRevealText(attributed:") == 3, \
        "正文 / 列表行 / 引用三处共用 HMStreamRevealText（前缀揭示）"
    # 9c) 节奏不变量（build 128）：首帧大文本不再 attach 瞬现；流式追平后收口同批新文本走排水不 snap。
    assert "revealed = clamped > Self.attachThreshold" not in reveal_src, \
        "旧首帧 attach 尾 2 启发式（>120 字直接 revealed=received-2）应移除"
    assert "revealed = 0\n                phase = .streaming" in reveal_src, \
        "首次观察且流式：一律从 0 逐字"
    assert "private var wasStreaming = false" in reveal_src
    assert "let wasStreaming = self.wasStreaming" in reveal_src
    assert "} else if wasRevealing || wasStreaming {" in reveal_src, \
        "流式→收口同批追加全文走 finish/drain，不因旧队列已追平而 snap"
    assert "self.wasStreaming = self.wasStreaming || isStreaming" in reveal_src, \
        "wasStreaming 粘性：两拍 sync 第二拍仍排水不 snap"
    # 9d) build 134：全程匀速 + 每帧最多 1 字（与镜像常量一致；旧追赶/排水加速常量已删除）。
    for token in ("static let baseRate: Double = 18", "static let maxCharsPerFrame: Int = 1",
                  "static let maxCarry: Double = 0.999", "static let maxStep: Double = 0.1",
                  "static let resumeGap: Double = 0.5", "static let hardBacklogLimit: Int = 20_000",
                  "static let hardLag: Double = 600"):
        assert token in reveal_src, f"HMStreamRevealPolicy 常量与镜像不一致：缺 {token}"
    for dead in ("static let maxRate", "static let maxLag", "static let drainTarget",
                 "static let drainMaxRate", "static let attachThreshold", "static let attachTail"):
        assert dead not in reveal_src, f"build 134 应删除无语义死常量 {dead}"
    for old_formula in ("Self.maxLag", "Self.maxRate", "Self.drainMaxRate", "Self.drainTarget"):
        assert old_formula not in reveal_src, f"旧追赶/排水加速公式残留 {old_formula}"
    assert "let remaining = max(Self.maxLag - elapsed, 0.25)" not in reveal_src, \
        "不得再有 backlog / elapsed 追赶公式"
    assert "rate = min(Self.maxRate, max(Self.baseRate, Double(backlog) / remaining))" not in reveal_src, \
        "不得再有流式追赶加速"
    assert "drainRate = Self.baseRate" in reveal_src, "排水速率固定 baseRate（不再冲 60）"
    assert "let rate: Double = phase == .draining && drainRate > 0 ? drainRate : Self.baseRate" in reveal_src, \
        "流式与排水统一按 baseRate"
    assert "let whole = min(Self.maxCharsPerFrame, Int(amount))" in reveal_src, \
        "硬约束每帧最多揭示 1 个字符"
    assert "carry = min(amount - Double(whole), Self.maxCarry)" in reveal_src, \
        "carry 封顶 <1，避免后续帧一次性补吐多字"
    # 9e) build 134：HMStreamRevealTests 按职责拆成 3 个测试文件，50 个用例总数不变。
    tests_dir = os.path.join(ROOT, "HarnessMobileTests")
    split_files = ["HMStreamRevealPolicyTests.swift", "HMStreamRevealQueueTests.swift",
                   "HMStreamRevealBoxTests.swift"]
    counts = []
    split_src = {}
    for name in split_files:
        tsrc = open(os.path.join(tests_dir, name), encoding="utf-8").read()
        split_src[name] = tsrc
        counts.append(tsrc.count("\n    func test"))
    assert counts == [23, 20, 7], f"测试拆分用例分布应为 [23, 20, 7]，实际 {counts}"
    assert sum(counts) == 50, f"50 个用例总数不变，实际 {sum(counts)}"
    assert not os.path.exists(os.path.join(tests_dir, "HMStreamRevealTests.swift")), \
        "旧 HMStreamRevealTests.swift 应已拆分删除"
    for token in ("HMStreamRevealPolicyTests", "HMStreamRevealQueueTests",
                  "HMStreamRevealBoxTests", "HMStreamRevealPrefixTests"):
        assert any(token in tsrc for tsrc in split_src.values()), f"拆分后缺少测试类 {token}"
    print(f"PASS test split: HMStreamRevealTests -> 3 files, 50 cases {counts} (Policy/Queue/Box+Prefix)")
    print(f"PASS source invariants: queue + cursor wiring + settled footer gate; "
          f"MarkdownView={len(view_src.splitlines())}/1200 HMStreamReveal={len(reveal_src.splitlines())}/1200")
    print("PASS prefix layout invariants: reveal branch slices revealed prefix Text; "
          "no full-text TextRenderer/hold layout; three shared call sites")
    print("PASS reveal rhythm invariants: first observation types from 0; finish-with-new-text drains (no snap)")

    # 10) build 130 P0-C：首帧解析时机策略镜像 + 与揭示队列协调的源码不变量
    #     （缓存命中 / 有收益的字节前缀增量 → 同步；冷长文本 → 轻量占位 + .task(id: text) 后台解析；
    #      流式追加只要可增量就同步续解析 → 当期进入 reveal plan，不等后台；
    #      P2-B：仅初始检查点前缀记录（无收益）时非流式冷长文本仍后台，流式同步整段）
    SYNC_LIMIT = 3000

    def parse_mode(is_cached, incremental_match, utf8_count, is_streaming):
        if is_cached:
            return "cached"
        if incremental_match == "resumable":
            return "incremental"
        if incremental_match == "initial" and is_streaming:
            return "synchronousFull"
        return "synchronousFull" if utf8_count <= SYNC_LIMIT else "background"

    assert parse_mode(True, "none", 10 ** 6, False) == "cached"
    assert parse_mode(True, "resumable", 10, True) == "cached"
    assert parse_mode(False, "resumable", 10 ** 6, False) == "incremental"
    assert parse_mode(False, "resumable", 10 ** 6, True) == "incremental"
    assert parse_mode(False, "none", 0, False) == "synchronousFull"
    assert parse_mode(False, "none", SYNC_LIMIT, False) == "synchronousFull"
    assert parse_mode(False, "none", SYNC_LIMIT + 1, False) == "background"
    assert parse_mode(False, "none", SYNC_LIMIT + 1, True) == "background"
    # P2-B：上一条短消息是下一条长回复的前缀（初始检查点 = 无前缀收益）→ 非流式冷长文本仍后台占位。
    assert parse_mode(False, "initial", SYNC_LIMIT + 1, False) == "background"
    assert parse_mode(False, "initial", SYNC_LIMIT + 1, True) == "synchronousFull"
    assert parse_mode(False, "initial", SYNC_LIMIT, False) == "synchronousFull"

    parser_src = open(os.path.join(HM, "HMMarkdownParser.swift"), encoding="utf-8").read()
    cache_src = open(os.path.join(HM, "HMMarkdownBlockCache.swift"), encoding="utf-8").read()
    assert "static let synchronousColdParseLimit = 3_000" in parser_src
    assert "enum HMMarkdownIncrementalMatch: Equatable, Sendable" in parser_src
    assert "static func parseMode(isCached: Bool," in parser_src
    assert "if incrementalMatch == .resumable { return .incremental }" in parser_src
    assert "if incrementalMatch == .initial && isStreaming { return .synchronousFull }" in parser_src
    assert "return allowsSynchronousColdParse(utf8Count: utf8Count) ? .synchronousFull : .background" in parser_src
    # 缓存：追加增长才增量续解析——前缀按精确 UTF-8 字节比较（不用 String.hasPrefix：规范等价会把
    # NFC/NFD 字节不同误判为前缀、旧字节偏移错位），空 source 忽略（否则任意文本命中、绕过 P0-C 后台），
    # 检查点 lineIndex > 0 才算有收益（.resumable）；结果写回全文缓存 + 增量环；后台同类请求共享在途任务。
    assert "normalized.utf8.starts(with: record.source.utf8)" in cache_src
    assert "normalized.hasPrefix(record.source)" not in cache_src, \
        "前缀判定不得用 String.hasPrefix（Unicode 规范等价 ≠ 字节前缀）"
    assert "where !record.source.isEmpty" in cache_src, "空 source 记录不得当任意文本的前缀"
    assert "return record.checkpoint.lineIndex > 0 ? .resumable : .initial" in cache_src
    assert "$0.source.utf8.elementsEqual(normalized.utf8)" in cache_src
    assert "HMMarkdownParser.parseResult(normalized: normalized, resuming: record.checkpoint)" in cache_src
    assert "Task.detached(priority: .userInitiated)" in cache_src
    assert "inFlight[text] = BackgroundParse(token: token, task: task)" in cache_src
    # 视图：body 不再同步整段 parse；冷长文本 → 轻量占位（不挂揭示视图）→ .task(id: text) 后台解析 → 回主线程写 @State。
    assert "HMMarkdownBlockCache.shared.blocks(for: text)" not in view_src, \
        "body 不得再直接同步整段解析（build 130 P0-C：缓存 / 增量 / 同步上限分流）"
    for token in ("@State private var asyncBlocks: AsyncBlocks?",
                  "@State private var settleGate = HMMarkdownSettleGate()",
                  "if let ready = asyncBlocks, ready.text == text { return }",
                  "let mode = HMMarkdownTextPolicy.parseMode(",
                  "isCached: cached != nil,",
                  "let match = cached == nil ? cache.incrementalMatch(for: text) : HMMarkdownIncrementalMatch.none",
                  "incrementalMatch: match,",
                  "isStreaming: isStreaming)",
                  "blocks = cache.incrementalBlocks(for: text) ?? cache.fullBlocks(for: text)",
                  "blocks = cache.fullBlocks(for: text)",
                  "case .background:",
                          ".task(id: text) {",
                  "let result = await HMMarkdownBlockCache.shared.parseInBackground(for: text)",
                  "if Task.isCancelled { return }",
                  "asyncBlocks = AsyncBlocks(text: text, blocks: result.blocks)",
                  "private func resolveBlocks() -> [HMMarkdownBlock]?",
                  "private var skeletonPlaceholder: some View",
                  "private func renderedBlocks(_ blocks: [HMMarkdownBlock]) -> some View"):
        assert token in view_src, f"MarkdownView.swift 缺少 build 130 接入 {token}"
    placeholder_block = view_src[view_src.index("private var skeletonPlaceholder"):
                                 view_src.index("private func skeletonBar")]
    assert "HMStreamReveal" not in placeholder_block and "Text(" not in placeholder_block, \
        "冷解析占位不得挂揭示视图 / 不得渲染文本（不显示旧文本块、不提前进 reveal plan）"
    render_block = view_src[view_src.index("private func renderedBlocks"):
                            view_src.index("private func notifySettledIfNeeded")]
    assert "let plan = Self.makePlan(from: blocks)" in render_block
    assert "let snapshot = revealSnapshot(plan)" in render_block
    assert "HMBlockArrivalFade(arriving: arrivals.arrive(entry.id, streaming: arrivalStreaming)," in render_block
    # build 133：只有原子块（!isRevealable：table/code/rule）走 arrival fade；
    # prose/list/quote 逐字揭示类块直接 itemView、不调用 arrivals.arrive（不淡入/不 +2pt 下移，不进 tracker）。
    reveal_branch = render_block.index("if entry.item.isRevealable {")
    fade_branch = render_block.index("HMBlockArrivalFade(arriving: arrivals.arrive(entry.id, streaming: arrivalStreaming),")
    assert reveal_branch < fade_branch, "逐字揭示块必须走不淡入的直出分支（位于原子块 arrival 分支之前）"
    assert render_block.count("arrivals.arrive(") == 1, "只有原子块分支调用 arrivals.arrive"
    assert render_block[reveal_branch:fade_branch].count(
        "itemView(entry, plan: plan, progress: snapshot.progress)") == 1, \
        "prose/list/quote 直出分支必须直接渲染 itemView（不套 HMBlockArrivalFade）"
    assert "var isRevealable: Bool {" in view_src
    assert "case .prose, .list, .quote: return true" in view_src
    assert "case .table, .code, .rule: return false" in view_src
    assert "只对 `.table/.code/.rule` 调用 `arrive`" in reveal_src, "tracker 文档/接线需明确只跟踪原子块"
    assert "revealSnapshot(plan)" not in placeholder_block
    # build 130 P2-1（Kimi 复核）：占位期不得派发 onRevealSettled（footer 不会在骨架上提前显形）；
    # blocks 落地后的渲染首拍补发一次（renderedBlocks 在 revealSnapshot 之后调 notifySettledIfNeeded），
    # 同一 (revealID, text) 去重，流式 / 排水期间清空标记以在下一轮落定重新派发。
    assert "final class HMMarkdownSettleGate" in view_src
    assert "notifySettledIfNeeded" not in placeholder_block and "settleGate" not in placeholder_block, \
        "占位分支不得触发落定通知（settleGate 门控只在 resolveBlocks / 渲染 / 回调里）"
    assert "guard let onRevealSettled, !isStreaming, !revealBox.isRevealing else { return }" not in view_src, \
        "旧的落定 guard 必须替换为 settleGate.blocksReady 门控"
    settle_block = view_src[view_src.index("private func notifySettledIfNeeded"):
                            view_src.index("private func combinedAttributed")]
    for token in ("if isStreaming || revealBox.isRevealing {",
                  "settleGate.noteUnsettled()",
                  "guard let onRevealSettled, settleGate.blocksReady else { return }",
                  "if settleGate.notifiedRevealID == revealID, settleGate.notifiedText == text { return }",
                  "settleGate.notifiedRevealID = revealID",
                  "settleGate.notifiedText = text",
                  "DispatchQueue.main.async(execute: onRevealSettled)"):
        assert token in settle_block, f"notifySettledIfNeeded 缺少 P2-1 门控 {token}"
    assert settle_block.index("settleGate.noteUnsettled()") < \
        settle_block.index("guard let onRevealSettled, settleGate.blocksReady else { return }") < \
        settle_block.index("DispatchQueue.main.async(execute: onRevealSettled)"), \
        "通知顺序：先处理流式/排水（清标记）→ 占位门控 → 去重 → 派发"
    assert "let snapshot = revealSnapshot(plan)" in render_block
    assert render_block.index("let snapshot = revealSnapshot(plan)") < \
        render_block.index("let _ = notifySettledIfNeeded()"), \
        "blocks 落地首拍：渲染路径必须在 revealSnapshot 之后补发落定通知"
    # build 130 P2-2：占位任务先让出 ~12ms 合并连发 chunk，再查缓存 / 启动 detached 解析（不并发多个过期整段解析）。
    assert "try? await Task.sleep(for: .milliseconds(12))" in placeholder_block
    assert placeholder_block.count("asyncBlocks = AsyncBlocks(text: text, blocks: hit)") == 2, \
        "合并等待前后各查一次缓存（等待期间别的视图/在途解析可能已写完）"
    assert placeholder_block.index("try? await Task.sleep(for: .milliseconds(12))") < \
        placeholder_block.index("parseInBackground(for: text)"), "先合并等待，再启动后台解析"
    assert view_src[view_src.index("private func resolveBlocks"):view_src.index("private func renderedBlocks")].count(
        "settleGate.notePlaceholder()") == 1, "占位判定只在 resolveBlocks 一处"
    # 揭示队列只在渲染路径 body 级同步（同一拍）：后台结果不直接改 revealBox / plan。
    assert view_src.count("revealBox.sync(") == 1, "revealBox.sync 只应在 revealSnapshot 内调用一次"
    assert view_src.count("HMStreamRevealText(attributed:") == 3
    print("PASS build 130 P0-C wiring: cached/incremental/short cold parse synchronous; long cold text shows "
          "skeleton + .task(id: text) background parse; reveal plan stays tied to the current blocks")

    print("ALL STREAM REVEAL REPLAY CHECKS PASSED")


if __name__ == "__main__":
    main()
