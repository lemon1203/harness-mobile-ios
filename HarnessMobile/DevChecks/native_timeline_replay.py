#!/usr/bin/env python3
"""native_timeline_replay.py — 原生固定高度时间线的静态契约与数值镜像（纯标准库）。

不依赖 Xcode / Swift：只读源码、做格式/API/危险 token 审查，并用 Python 独立镜像几何公式。
不检查 docs / project.yml / version / HANDOFF；不替代 XCTest 编译与真实 UIKit 布局。

用法（仓库根目录）：
    python -B HarnessMobile/DevChecks/native_timeline_replay.py
退出码：0 全部通过；1 有 FAIL（继续跑完，打印全部失败项）。
"""
from __future__ import annotations

import math
import random
import re
import sys
from bisect import bisect_left
from pathlib import Path

HERE = Path(__file__).resolve()
ROOT = HERE.parents[2]
HM = ROOT / "HarnessMobile"
MAX_LINES = 1200

PASS = 0
FAIL = 0
FAILURES: list[str] = []


def check(ok: bool, label: str, detail: str = "") -> bool:
    global PASS, FAIL
    if ok:
        PASS += 1
        print(f"PASS {PASS + FAIL:02d} {label}")
        return True
    FAIL += 1
    FAILURES.append(f"{label}: {detail}")
    print(f"FAIL {PASS + FAIL:02d} {label}: {detail}")
    return False


def read(path: Path) -> str:
    try:
        return path.read_text(encoding="utf-8")
    except OSError as exc:  # noqa: BLE001
        return ""
    except UnicodeDecodeError as exc:  # noqa: BLE001
        print(f"FAIL read {path.name}: {exc}")
        return ""


def mask_swift(src: str) -> str:
    """把注释和字符串内容替换为空格，保留换行和结构大括号，便于 token/函数体扫描。"""
    out: list[str] = []
    i = 0
    n = len(src)
    mode = "code"  # code | line | block | string | mstring
    while i < n:
        c = src[i]
        nxt = src[i + 1] if i + 1 < n else ""
        if mode == "code":
            if c == "/" and nxt == "/":
                mode = "line"
                out.extend("  ")
                i += 2
                continue
            if c == "/" and nxt == "*":
                mode = "block"
                out.extend("  ")
                i += 2
                continue
            if src[i : i + 3] == '"""':
                mode = "mstring"
                out.extend("   ")
                i += 3
                continue
            if c == '"':
                mode = "string"
                out.append(" ")
                i += 1
                continue
            out.append(c)
            i += 1
            continue
        if mode == "line":
            if c == "\n":
                mode = "code"
                out.append("\n")
            else:
                out.append(" ")
            i += 1
            continue
        if mode == "block":
            if c == "*" and nxt == "/":
                mode = "code"
                out.extend("  ")
                i += 2
                continue
            out.append("\n" if c == "\n" else " ")
            i += 1
            continue
        # string / mstring
        if c == "\\" and i + 1 < n:
            # 插值表达式按代码处理会破坏括号平衡；本 replay 只检查简单 token，整体按字符串屏蔽。
            out.extend("  ")
            i += 2
            continue
        if mode == "string" and c == '"':
            mode = "code"
            out.append(" ")
            i += 1
            continue
        if mode == "mstring" and src[i : i + 3] == '"""':
            mode = "code"
            out.extend("   ")
            i += 3
            continue
        out.append("\n" if c == "\n" else " ")
        i += 1
    return "".join(out)


def function_bodies(masked: str) -> list[tuple[str, str, int]]:
    """返回 (header, body, 起始行号)。只处理带 `{...}` 体的 func（协议声明会被跳过）。"""
    result: list[tuple[str, str, int]] = []
    for match in re.finditer(r"\bfunc\b", masked):
        brace = masked.find("{", match.end())
        if brace < 0:
            continue
        header = masked[match.end() : brace]
        # 若 func 与 { 之间出现另一个 func/分号，说明是协议声明或异常；跳过。
        if "func" in header or ";" in header:
            continue
        depth = 0
        end = brace
        while end < len(masked):
            if masked[end] == "{":
                depth += 1
            elif masked[end] == "}":
                depth -= 1
                if depth == 0:
                    break
            end += 1
        if depth != 0:
            continue
        result.append((header, masked[brace : end + 1], masked.count("\n", 0, match.start()) + 1))
    return result


# ---------- 独立 Python 几何镜像 ----------

def bottom_offset_y(inset_top: float) -> float:
    return -max(0.0, inset_top) - 1.0


def max_offset_y(content_height: float, bounds_height: float, inset_top: float, inset_bottom: float) -> float:
    return max(bottom_offset_y(inset_top), content_height + inset_bottom - bounds_height)


def clamped_offset(proposed: float, content_height: float, bounds_height: float,
                   inset_top: float, inset_bottom: float) -> float:
    lower = bottom_offset_y(inset_top)
    upper = max_offset_y(content_height, bounds_height, inset_top, inset_bottom)
    return min(max(proposed, lower), max(lower, upper))


def screen_y(offset_y: float, constant_c: float, local_y: float) -> float:
    return offset_y + constant_c - local_y


def prefix_heights(heights: list[float]) -> list[float]:
    out = [0.0]
    for h in heights:
        out.append(out[-1] + max(0.0, h))
    return out


def compensated_offset(old_prefix: list[float], new_prefix: list[float],
                       anchor_old_index: int, anchor_new_index: int, offset_before: float) -> float:
    return offset_before + (new_prefix[anchor_new_index + 1] - old_prefix[anchor_old_index + 1])


def mirror_tests() -> None:
    # 1) 基础数值镜像（固定向量）。
    check(prefix_heights([10.0, 20.5, 0.0, 30.25]) == [0.0, 10.0, 30.5, 30.5, 60.75], "mirror prefix sums")
    check(abs(screen_y(123.5, 852.0, 777.5) - 198.0) < 1e-12, "mirror screenY flipped vector")
    check(bottom_offset_y(0) == -1 and bottom_offset_y(98) == -99 and bottom_offset_y(100) == -101
          and bottom_offset_y(120) == -121 and bottom_offset_y(-5) == -1, "mirror bottomOffsetY vectors")
    check(max_offset_y(200, 800, 120, 68) == -121 and max_offset_y(8000, 1000, 100, 80) == 7080, "mirror maxOffsetY short/tall vectors")
    check(clamped_offset(-500, 8000, 1000, 100, 80) == -101
          and clamped_offset(9000, 8000, 1000, 100, 80) == 7080
          and clamped_offset(50, 200, 800, 120, 68) == -121, "mirror clampedOffset vectors")

    # 2) 锚补偿与旧 HMChatScrollPolicy.anchorRestoredOffset 的符号语义一致。
    old_items = [f"m{i}" for i in range(5)]
    # 取足够高的内容，让固定向量的锚补偿处于非 clamp 区间。
    old_heights = [600.0, 800.0, 700.0, 500.0, 600.0]
    new_heights = [400.0] + old_heights + [300.0]
    new_items = ["new0"] + old_items + ["older0"]
    old_prefix = prefix_heights(old_heights)
    new_prefix = prefix_heights(new_heights)
    anchor_old = 2
    anchor_new = new_items.index(old_items[anchor_old])
    before = 500.0
    raw = compensated_offset(old_prefix, new_prefix, anchor_old, anchor_new, before)
    after = clamped_offset(raw, new_prefix[-1], 800.0, 98.0, 60.0)
    old_screen = screen_y(before, 800.0, old_prefix[anchor_old + 1])
    new_screen_at_old = screen_y(before, 800.0, new_prefix[anchor_new + 1])
    old_policy = clamped_offset(before - (new_screen_at_old - old_screen), new_prefix[-1], 800.0, 98.0, 60.0)
    check(abs(after - old_policy) < 1e-9, "mirror anchor matches legacy anchorRestoredOffset")
    check(abs(screen_y(after, 800.0, new_prefix[anchor_new + 1]) - old_screen) < 1e-9, "mirror anchor keeps screen position when unclamped")

    # 3) 纯尾部 append：旧行前缀不变，浏览 offset 不变。
    appended_prefix = prefix_heights(old_heights + [10.0, 20.0])
    check(appended_prefix[: len(old_heights) + 1] == old_prefix, "mirror pure tail append leaves old prefixes unchanged")
    check(compensated_offset(old_prefix, appended_prefix, 2, 2, before) == before, "mirror pure tail append compensation is zero")

    # 4) 随机 200 组：非 clamp 锚点漂移 < 1e-9；clamp 与旧公式一致。
    rng = random.Random(0xC0FFEE)
    nonclamped = 0
    clamped = 0
    for case in range(200):
        old_count = rng.randint(8, 20)
        old_h = [float(rng.randint(50, 300)) for _ in range(old_count)]
        changed = old_h[:]
        for _ in range(rng.randint(0, 3)):
            changed[rng.randrange(old_count)] = float(rng.randint(40, 360))
        pre = [float(rng.randint(40, 160)) for _ in range(rng.randint(0, 2))]
        app = [float(rng.randint(40, 160)) for _ in range(rng.randint(0, 2))]
        new_h = pre + changed + app
        op = prefix_heights(old_h)
        np = prefix_heights(new_h)
        a_old = rng.randrange(old_count)
        a_new = len(pre) + a_old
        bounds_h, inset_top, inset_bottom = 800.0, 98.0, 60.0
        old_min = bottom_offset_y(inset_top)
        old_max = max_offset_y(op[-1], bounds_h, inset_top, inset_bottom)
        offset = old_min + rng.random() * max(0.0, old_max - old_min)
        raw_offset = compensated_offset(op, np, a_old, a_new, offset)
        new_min = bottom_offset_y(inset_top)
        new_max = max_offset_y(np[-1], bounds_h, inset_top, inset_bottom)
        final = clamped_offset(raw_offset, np[-1], bounds_h, inset_top, inset_bottom)
        legacy = clamped_offset(
            offset - (screen_y(offset, bounds_h, np[a_new + 1]) - screen_y(offset, bounds_h, op[a_old + 1])),
            np[-1], bounds_h, inset_top, inset_bottom,
        )
        if abs(final - legacy) >= 1e-9:
            raise AssertionError(f"random anchor case {case}: final={final} legacy={legacy}")
        if raw_offset < new_min or raw_offset > new_max:
            clamped += 1
        else:
            nonclamped += 1
            drift = abs(screen_y(final, bounds_h, np[a_new + 1]) - screen_y(offset, bounds_h, op[a_old + 1]))
            if drift >= 1e-9:
                raise AssertionError(f"random anchor case {case}: non-clamped drift {drift}")
    check(nonclamped > 0 and clamped > 0 and nonclamped + clamped == 200,
          "mirror 200 random anchors (non-clamped drift < 1e-9)",
          f"nonclamped={nonclamped}, clamped={clamped}")
    check(abs(math.ceil(16.0 + 10.2) - (16 + math.ceil(10.2))) < 1e-12, "mirror integral topGap + content ceil formula")


def history_mirror_tests() -> None:
    # 同一组短页，连续每秒上滑 4 屏，网络到落表每页 300ms。负值表示提交前已撞到顶。
    def headroom(runway: int, interval: int) -> list[int]:
        remaining = runway
        before_commit = []
        for page, height in enumerate((350, 700, 1400, 5000)):
            elapsed = 300 if page == 0 else max(300, interval)
            remaining -= 4 * elapsed  # 1000pt/屏
            before_commit.append(remaining)
            if remaining <= 0:
                break
            remaining += height
        return before_commit

    check(headroom(2800, 350) == [1600, 550, -150]
          and headroom(6000, 200) == [4800, 3950, 3450, 3650],
          "mirror 4 screens/s with 300ms commits: build 145 hits top on page 3, refill keeps >=3.45 screens")

    # 固定 offset，分别模拟慢落表、快落表和只有游标前进的页。单位为 ms 与 pt。
    def refill(pages: list[tuple[int, int]]) -> list[int]:
        starts = []
        content, offset = 8000, 5000
        now = empty = 0
        for through_commit, added_height in pages:
            distance = max_offset_y(content, 1000, 100, 80) - offset
            if not 0 <= distance <= 10000 or len(starts) >= 8 or empty >= 2:
                break
            starts.append(now)
            content += added_height
            empty = 0 if added_height else empty + 1
            now += max(200, through_commit) if added_height else through_commit + 1200
        return starts

    check(refill([(80, 180), (580, 250), (60, 4000), (80, 100)]) == [0, 200, 780, 980],
          "mirror short commits refill at the remaining deadline (10-screen runway), stop beyond ten screens")
    check(refill([(300, 0), (350, 0), (100, 800)]) == [0, 1500]
          and refill([(300, 0), (80, 100), (300, 0), (100, 800)]) == [0, 1500, 1700, 3200]
          and len(refill([(80, 20)] * 30)) == 8,
          "mirror two empty pages pause, visible progress clears streak, eight-page gesture limit")

    # 旧边界消息与末尾历史栏之间只插入新消息。并发尾行变高/运行状态消失等到停稳。
    def isolate(old: list[str], incoming: list[str]) -> list[str] | None:
        end = len(old) - int(old[-1:] == ["bar"])
        new_end = len(incoming) - int(incoming[-1:] == ["bar"])
        if not end or old[end - 1] not in incoming:
            return None
        older = incoming[incoming.index(old[end - 1]) + 1:new_end]
        if not older or any(row in old or not row.startswith("m") for row in older):
            return None
        return old[:end] + older + old[end:]

    old = ["status", "m3", "m2", "bar"]
    combined = ["m4", "m3", "m2", "m1", "m0"]
    staged = isolate(old, combined)
    check(staged == ["status", "m3", "m2", "m1", "m0", "bar"]
          and isolate(staged, combined) is None
          and isolate(old, ["m3", "m1"]) is None
          and isolate(old, ["m2", "m3", "m1"]) is None,
          "mirror mixed live changes and local final page insert once, missing/reordered boundary defers")
    old_prefix = prefix_heights([40, 1300, 180, 76])
    staged_prefix = prefix_heights([40, 1300, 180, 140, 260, 76])
    final_prefix = prefix_heights([200, 1420, 180, 140, 260])
    y = max_offset_y(old_prefix[-1], 800, 100, 80)
    check(compensated_offset(old_prefix, staged_prefix, 2, 2, y) == y
          and compensated_offset(old_prefix, staged_prefix, 3, 5, y) == y + 400
          and compensated_offset(staged_prefix, final_prefix, 2, 2, y) == y + 280,
          "mirror tall bar uses message anchor, zero scroll correction during insert, tail delta only on settle")


def reveal_projection_tests() -> None:
    """全文布局固定，只有已显示的行进入表。反例：旧内容 100 + 正文 600，首行 20，B 仍空 519pt。"""
    base = bottom_offset_y(100)
    for full, shown, gap in ((240, 0, 240), (600, 20, 519), (2600, 20, 519)):
        target = base + full - shown
        assert target - clamped_offset(target, 100 + full, 800, 100, 60) == gap
    for history in (0, 100, 500, 8000):
        for full in (60, 240, 600, 2600):
            for trailer in (0, 36, 36 + 340):  # footer/过程，另有独立 status 40
                for visible in (0, 20, 40, full):
                    content = prefix_heights([40, 12 + full + trailer - (full - visible), history])
                    assert clamped_offset(base, content[-1], 800, 100, 60) == base
                    top = screen_y(base, 800, content[2]) + 12
                    assert top + visible + trailer == screen_y(base, 800, content[1])
                    assert screen_y(base, 800, content[3]) == 800 + base - history - 52 - trailer - visible
                    if history == 8000:
                        old = prefix_heights([40, 12 + trailer, history])
                        offset = compensated_offset(old, content, 2, 2, 350)
                        assert screen_y(offset, 800, content[3]) == screen_y(350, 800, old[3])
    # 前缀镜像：nil=全文、空=0、行粒度、缺 key 停、atomic 整块、clamp。
    # item = (unitID, atomic, frameMinY, frameMaxY, textMinY, [(charStart, charEnd, bottomInText), ...], charCount, utf16s)
    def prefix_mirror(size_h: float, items: list[tuple], state: dict[str, int] | None) -> float:
        if state is None: return size_h
        if not state: return 0.0
        bottom = 0.0
        for uid, atomic, min_y, max_y, text_y, lines, char_count, utf16s in items:
            if uid not in state: break
            chars = min(max(0, state[uid]), char_count)
            if atomic or chars >= char_count:
                bottom = max_y
                continue
            if chars <= 0: break
            n = bisect_left(lines, utf16s[chars], key=lambda line: line[0])
            if n: bottom = max_y if n == len(lines) else min_y + text_y + lines[n - 1][2]
            break
        else: return size_h
        return min(size_h, max(0.0, bottom))

    synth = [
        ("p0", False, 0.0, 60.0, 0.0, [(0, 5, 25.0), (5, 12, 50.0), (12, 18, 60.0)], 18, list(range(19))),
        ("c1", True, 76.0, 180.0, 0.0, [], 0, [0]),
        ("q2", False, 196.0, 250.0, 4.0, [(0, 3, 20.0), (3, 6, 46.0)], 6, list(range(7))),
    ]
    assert prefix_mirror(250, synth, None) == 250 and prefix_mirror(250, synth, {}) == 0
    assert prefix_mirror(250, synth, {"p0": 1}) == 25 and prefix_mirror(250, synth, {"p0": 5}) == 25
    assert prefix_mirror(250, synth, {"p0": 6}) == 50  # 同行不同字不变，跨行才变
    assert prefix_mirror(250, synth, {"p0": 18, "c1": 0}) == 180  # atomic 值 0 即整块
    assert prefix_mirror(250, synth, {"p0": 18, "c1": 0, "q2": 2}) == 196 + 4 + 20  # quote textMinY 偏移
    assert prefix_mirror(250, synth, {"p0": 18, "c1": 0, "q2": 4}) == 250  # 末行已含下内边距
    assert prefix_mirror(250, synth, {"p0": 18, "q2": 6}) == 60  # 缺 key 隐藏，不跨空洞
    assert prefix_mirror(250, synth, {"p0": 99}) == 60 and prefix_mirror(250, synth, {"p0": -3}) == 0
    starts = [i * 7 + i // 5 for i in range(4096)]
    for start in starts[::7]:
        for end in (start, start + 1):
            assert bisect_left(starts, end) == sum(s < end for s in starts), (start, end)

    # 源码契约：逐字只绘制；跨行只排 ID，经既有门控、行事务与锚点提交。
    def bodies_of(name: str) -> dict[str, str]:
        return {h.partition("(")[0].strip(): " ".join(b.split())
                for h, b, _ in function_bodies(mask_swift(read(HM / name)))}

    ctrl = bodies_of("HMNativeTimelineTableController.swift")
    scr = bodies_of("HMNativeTimelineTableController+Scrolling.swift")
    host = bodies_of("HMNativeTimelineHostViewController.swift")
    md = bodies_of("HMNativeMarkdownLayout.swift")
    pol_raw = mask_swift(read(HM / "HMChatTimelinePolicy.swift"))

    row = bodies_of("HMNativeRowModel.swift")
    ar, tick = ctrl["applyReveal"], scr["updateStreamingReveal"]
    assert not any(t in ar + tick for t in ("setContentOffset", "setOffsetRaw", "layoutIfNeeded", "beginUpdates", "reloadData", "updateRows("))
    assert "scheduleFlush()" not in ar and 0 < tick.index("revealHeightChange(") < tick.index("pendingRevealRows.insert(id)") < tick.index("scheduleFlush()")
    assert "pendingRowUpdates[id] == nil" in scr["mergePendingRevealRows"] and "precomputed: layouts[index]" in scr["mergePendingRevealRows"]
    flush = ctrl["flushPending"]
    assert flush.index("applyStructural(mergingRowUpdates(into: pending)") < flush.index("if canApplyRowUpdates(), !pendingRevealRows.isEmpty") < flush.index("applyRowUpdates(updates,")
    assert all(t in scr["mergingRowUpdates"] for t in ("canApplyRowUpdates()", "pendingRowUpdates.removeValue(forKey: row.id)",
            "models[index] = patch.row", "precomputed[row.id] = patch.precomputed", "refresh.insert(row.id)"))
    assert "pendingRowUpdates.removeAll" not in ctrl["applyStructural"] and "pendingRowUpdates.removeAll()" in ctrl["applyRows"]
    assert "projectingReveal(revealByMessage[messageID])" in ctrl["makeRowLayout"]
    assert all("makeRowLayout(for: row" in ctrl[k] for k in ("applyStructural", "applyRowUpdates"))
    assert "ceil(doc.revealedPrefixHeight(for: state))" in row["revealHeightChange"]
    assert all(t in row["projectingReveal"] for t in ("fullLayout ?? self", "rect.origin.y -= hidden", "rowHeight: full.rowHeight - hidden"))
    views = mask_swift(read(HM / "HMNativeMarkdownBlockViews.swift"))
    assert "revealManager.invalidateDisplay(forCharacterRange: changed)" in views and "clipsToBounds = true" in views

    rph = md.get("revealedPrefixHeight", "")
    for tok in ("utf16Length(forRevealedCharacters: characters)", "revealUnitByID", "item.lastRevealedFragment(beforeUTF16: end)",
                "item.textRect.minY", "item.frame.maxY"):
        assert tok in rph, f"revealedPrefixHeight missing {tok}"
    search, measure = md["lastRevealedFragment"], md["layout"]
    assert "while low < high" in search and "lineFragments[mid].characterRange.location < end" in search and ".last(where:" not in rph
    assert measure.count("ensureLayout(") == 1 and "manager.usedRect" in measure and "manager.characterRange" in measure
    assert "usesFontLeading = true" in measure and "lineFragmentPadding = 0" in measure and "collectFragments: true" in md["revealLayout"]
    assert md["make"].count("HMNativeTextMeasurer.revealLayout(") == 3 and "width: safeWidth, height: measured.height" in md["flushProse"]
    assert "width: measured.width" not in md["flushProse"] and "frame: item.textRect" in mask_swift(read(HM / "HMNativeMarkdownBlockViews.swift"))

    rb = host.get("performRebuild", "")
    assert 0 < rb.index("setTailMessage(") < rb.index("revealCoordinator.updateMessage(") < rb.index("listController.applyRows(")
    assert "listController.updateStreamingReveal(" in host["viewDidLoad"] and "revealByMessage[messageID] == nil" in rb
    env = bodies_of("HMNativeStoreRowAdapter.swift")["makeEnvironment"]
    assert all(t in env for t in ("planKey.isSending", "builder.snapshot.lastMessageID", "builder.snapshot.lastAssistantID"))
    mapper = bodies_of("HMNativeTimelineModelMapper.swift")
    assert all(t in mapper["isStreamingAssistant"] for t in ("isSending", "message.sourceSeq == nil", "message.id == lastAssistantID", "message.id == lastMessageID"))
    assert "richMessage.isStreaming" not in mapper["richAssistantSections"] and "env.isStreamingAssistant(message)" in mapper["legacyCoreSections"]
    assert all(".markdown(doc, isStreaming: isStreamingMessage)" in mapper[k] and "revealSettled ?? !isStreamingMessage" in mapper[k] for k in ("legacyCoreSections", "richAssistantSections"))
    plan = mask_swift(read(HM / "ChatView+NativeTimeline.swift"))
    assert "chronologicalItems.append(.runningStatus)" in plan and ".liveActivity" not in plan
    resume = bodies_of("HMNativeRevealCoordinator.swift")
    assert "parkStreamingTail()" in resume["attachSession"] and "clearEntries()" in resume["attachSession"]
    assert all(t in resume["takeParkedTail"] for t in ("$0.scope == scope", "parked.messageID == messageID", "oldTurn != turn"))
    assert "initialReveals: revealCoordinator.activeStates" in rb and "revealByMessage.removeAll" not in ctrl["applyStructural"]
    assert "geometryChanged ? HMNativeTimelineGeometry" in ctrl["applyRowUpdates"] and " : oldGeo" in ctrl["applyRowUpdates"]
    jump = host["startJumpFlow"]
    assert 0 <= jump.find("Task {") < jump.find("self.isJumpValid(") < jump.find("startInput.onJumpBegan()") < jump.find("submittedJumpAnchor = anchor")
    assert "self.jumpToken == generation" in scr["notifyJumpCompleted"] and "submittedJumpAnchor == id" in host["didCompleteJump"]
    assert "delegate?.didBeginUserDrag()" in scr["scrollViewWillBeginDragging"] and "cancelJumpPump(notifyBinding: true)" in host["didBeginUserDrag"]

    assert "static let prefetchLookaheadScreens: CGFloat = 10" in pol_raw
    assert "followBottomOffsetY" not in pol_raw and "effectiveBottomOffsetY" not in scr
    assert "bottomOffsetY(insetTop: appliedInsetTop)" in ctrl["currentBottomOffsetY"]
    # 全文测量原件不变。
    assert "return doc.size" in mask_swift(read(HM / "HMNativeRowModel.swift")) and "case .markdown(let doc, _):" in mask_swift(read(HM / "HMNativeRowModel.swift"))


def main() -> int:
    print("== native_timeline_replay: static contract + numeric mirror ==")
    # 先跑镜像，确保即使实现文件被拆分/暂缺，也能给出公式回归结论。
    try:
        mirror_tests()
        history_mirror_tests()
        reveal_projection_tests()
    except AssertionError as exc:
        check(False, "numpy-free geometry mirror", str(exc))

    required = [
        "HMNativeTimelineGeometry.swift",
        "HMNativeRowModel.swift",
        "HMNativeMarkdownLayout.swift",
        "HMNativeRevealCoordinator.swift",
        "HMNativeRowCell.swift",
        "HMNativeTimelineTableController.swift",
        "HMNativeTimelineTableController+Scrolling.swift",
        "HMNativeTimelineTableController+DataSource.swift",
    ]
    missing = [name for name in required if not (HM / name).is_file()]
    check(not missing, "required native files exist", "missing: " + ", ".join(missing))

    all_native = sorted(HM.glob("HMNative*.swift"))
    check(len(all_native) >= 8, "native implementation has landed", f"only {len(all_native)} HMNative*.swift files")
    too_long = []
    lines_report = []
    for path in all_native:
        text = read(path)
        n = len(text.splitlines())
        lines_report.append(f"{path.name}={n}")
        if n >= MAX_LINES:
            too_long.append(f"{path.name}={n}")
    check(not too_long, f"all HMNative*.swift (incl. split member/section/data-source files) < {MAX_LINES} lines",
          "; ".join(too_long) if too_long else f"checked {len(all_native)} files")
    print("  lines: " + ", ".join(lines_report))

    # 关键 API 串（读注释剥离后的代码，避免只在注释里出现也能通过）。
    def code_of(name: str) -> str:
        return mask_swift(read(HM / name))

    geometry = code_of("HMNativeTimelineGeometry.swift")
    geometry_raw = read(HM / "HMNativeTimelineGeometry.swift")
    geometry_flat = re.sub(r"\s+", " ", geometry)
    geometry_checks = {
        "geometry ledger type": "struct HMNativeTimelineGeometry" in geometry,
        "prefix construction": "prefix.append((prefix.last ?? 0) + h)" in geometry,
        "height cache type": "final class HMNativeHeightCache" in geometry,
        "screenY API": "static func screenY(offsetY: CGFloat, constantC: CGFloat, localY: CGFloat) -> CGFloat" in geometry,
        "compensatedOffset API": "static func compensatedOffset(old: HMNativeTimelineGeometry," in geometry,
        "transaction plan API": "static func plan(old: HMNativeTimelineGeometry," in geometry,
        "bottomOffsetY formula": "-max(0, insetTop) - 1" in geometry,
        "maxOffsetY formula": "max(bottomOffsetY(insetTop: insetTop), contentHeight + insetBottom - boundsHeight)" in geometry,
        "clampedOffset formula": "return min(max(proposed, lower), max(lower, upper))" in geometry,
        "screenY formula": "offsetY + constantC - localY" in geometry,
        "compensation formula": "return offsetBefore + (newTop - oldTop)" in geometry,
    }
    for label, ok in geometry_checks.items():
        check(ok, f"HMNativeTimelineGeometry: {label}")

    rowmodel = code_of("HMNativeRowModel.swift")
    rowmodel_flat = re.sub(r"\s+", " ", rowmodel)
    for token, label in [
        ("final class HMNativeRowLayout", "layout result type"),
        ("enum HMNativeRowHeightCalculator", "height calculator type"),
        ("static func layout(model: HMNativeRowModel, viewportWidth: CGFloat, fontScale: CGFloat = 1) -> HMNativeRowLayout", "layout API"),
        ("static let contentGutter: CGFloat = 16", "content gutter 16"),
        ("static let readableWidth: CGFloat = 760", "readable width 760"),
        ("static let sectionSpacing: CGFloat = 8", "section spacing 8"),
        ("ceil(model.topGap + y)", "rowHeight includes topGap"),
        ("static let layoutHeight: CGFloat = 28", "footer height 28"),
    ]:
        check(token in rowmodel_flat, f"HMNativeRowModel: {label}")

    md = code_of("HMNativeMarkdownLayout.swift")
    for token, label in [
        ("final class HMNativeMarkdownDocumentLayout", "document layout type"),
        ("static func make(blocks: [HMMarkdownBlock], width: CGFloat, scale: CGFloat,", "markdown make API"),
        ("func glyphClipUTF16Length(revealedCharacters: Int) -> Int", "glyph clip API"),
        ("func utf16Length(forRevealedCharacters characters: Int) -> Int", "UTF-16 reveal API"),
        ("static func boundaries(for string: String) -> [Int]", "grapheme boundary API"),
        ("wrap: false", "non-wrapping code path"),
    ]:
        check(token in md, f"HMNativeMarkdownLayout: {label}")

    # 视图/行 cell/控制器：SwiftUI hosting/自动高度全部禁止。显式白名单只留给空态宿主/SwiftUI sheet 桥接。
    SWIFTUI_ALLOWLIST = {
        "HMNativeEmptyStateHostView.swift",
        "HMNativeTimelineSheetBridgeView.swift",
    }
    view_files = sorted(p for p in all_native if p.name.endswith("Views.swift"))
    target_names = [p.name for p in view_files]
    for extra in ("HMNativeRowCell.swift", "HMNativeTimelineTableController.swift",
                  "HMNativeTimelineTableController+Scrolling.swift",
                  "HMNativeTimelineTableController+DataSource.swift"):
        if extra not in target_names and (HM / extra).is_file():
            target_names.append(extra)
    checked_targets = [n for n in target_names if (HM / n).is_file()]
    check(len(checked_targets) >= 3, "view/rowcell/controller files available for audit", f"checked={checked_targets}")
    forbidden = ["import SwiftUI", "UIHostingConfiguration", "automaticDimension", "preferredLayoutAttributesFitting"]
    for name in checked_targets:
        text = code_of(name)
        if name in SWIFTUI_ALLOWLIST:
            # 明确允许的空态宿主/sheet 桥接仍不允许自动尺寸，只跳过 SwiftUI 相关两个 token。
            local = forbidden[2:]
        else:
            local = forbidden
        hits = [token for token in local if token in text]
        check(not hits, f"{name}: no SwiftUI host / automatic row sizing", f"hits: {hits}")
    allowed_swiftui = [n for n in checked_targets if n in SWIFTUI_ALLOWLIST]
    print("  SwiftUI allowlist (empty-state host/sheet bridge only): "
          + (", ".join(sorted(SWIFTUI_ALLOWLIST)) if allowed_swiftui else "none currently used"))

    rowcell = code_of("HMNativeRowCell.swift")
    check("final class HMNativeRowCell" in rowcell, "HMNativeRowCell type exists",
          "missing class declaration/file" if not rowcell else "class token not found")

    controller = code_of("HMNativeTimelineTableController.swift")
    scrolling = code_of("HMNativeTimelineTableController+Scrolling.swift")
    data_source = code_of("HMNativeTimelineTableController+DataSource.swift")
    vc_code = controller + "\n" + scrolling + "\n" + data_source
    data_source_split_ok = (
        "extension HMNativeTimelineTableController" in data_source
        and "func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat" in data_source
        and "func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat" in data_source
        and "func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell" in data_source
    )
    check(data_source_split_ok, "DataSource split exists with cell/height/estimated height methods")
    for token, label in [
        ("final class HMNativeTimelineTableController: UIViewController, UITableViewDataSource, UITableViewDelegate",
         "direct UITableViewDataSource/Delegate controller"),
        ("func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat",
         "heightForRowAt API"),
        ("func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat",
         "estimatedHeightForRowAt API"),
        ("func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell",
         "cellForRowAt API"),
        ("func scrollViewDidScroll(_ scrollView: UIScrollView)",
         "scrollViewDidScroll API"),
        ("override func viewDidLayoutSubviews()", "viewDidLayoutSubviews API"),
        ("tableView.reloadData()", "reloadData used for full geometry changes"),
    ]:
        check(token in vc_code, f"controller: {label}")

    banned_vc = {
        "diffable": "diffable",
        "UITableViewDiffableDataSource": "UITableViewDiffableDataSource",
        "reconfigureRows": "reconfigureRows",
    }
    hits = [label for token, label in banned_vc.items() if token in vc_code]
    check(not hits, "controller: direct data source has no diffable/reconfigureRows", f"hits: {hits}")

    # 热路径：五个指定方法必须有体，且方法体内不得显式 layoutIfNeeded / reloadData。
    hot_targets = {
        "heightForRowAt": ["layoutIfNeeded", "reloadData"],
        "estimatedHeightForRowAt": ["layoutIfNeeded", "reloadData"],
        "cellForRowAt": ["layoutIfNeeded", "reloadData"],
        "scrollViewDidScroll": ["layoutIfNeeded", "reloadData"],
        "viewDidLayoutSubviews": ["layoutIfNeeded", "reloadData"],
    }
    bodies = function_bodies(scrolling) + function_bodies(controller) + function_bodies(data_source)
    found_names = set()
    for header, body, start_line in bodies:
        for name, banned in hot_targets.items():
            needs_table_prefix = name in ("heightForRowAt", "estimatedHeightForRowAt", "cellForRowAt")
            matches = name in header and (not needs_table_prefix or "tableView" in header)
            if matches:
                found_names.add(name)
                hits = [token for token in banned if token in body]
                check(not hits, f"hot path {name} (near line {start_line}): no explicit layout/reload",
                      f"hits: {hits}")
    missing_hot = [name for name in hot_targets if name not in found_names]
    check(not missing_hot, "hot-path methods found", "missing: " + ", ".join(missing_hot))

    # 行高查询只读 geometry 账本：不得测量、configure cell、改表或写 offset。
    def body_for_table_method(method: str) -> tuple[str, int] | tuple[None, None]:
        for header, body, start_line in bodies:
            if method in header and ("tableView" in header or method == "viewDidLayoutSubviews"):
                return body, start_line
        return None, None

    ledger_forbidden = (
        "HMNativeRowHeightCalculator", "makeRowLayout", "makeEmptyStateLayout",
        "configureCell", "dequeue", "cellForRow", "reloadData", "reloadRows",
        "insertRows", "deleteRows", "beginUpdates", "endUpdates", "performBatchUpdates",
        "layoutIfNeeded", "setContentOffset", "geometry =",
    )
    for method in ("heightForRowAt", "estimatedHeightForRowAt"):
        body, start_line = body_for_table_method(method)
        flat = re.sub(r"\s+", " ", body or "")
        reads_ledger = (
            body is not None
            and "geometry.height(at: indexPath.row)" in flat
            and flat.count("geometry.") == 1
            and not any(token in flat for token in ledger_forbidden)
        )
        check(reads_ledger, f"{method} reads only geometry ledger (no measure/cell/table/layout/offset)",
              f"body near line {start_line}: {flat[:180]}")

    # changedRowIDs 过滤接口：批量 updateRows 只处理调用方声明的变化行。
    changed_checks = []
    for header, body, start_line in bodies:
        flat_header = re.sub(r"\s+", " ", header)
        flat_body = re.sub(r"\s+", " ", body)
        if "updateRows(" in flat_header:
            changed_checks.append(
                "changedRowIDs: Set<HMNativeRowID>? = nil" in flat_header
                and "if let changedRowIDs, !changedRowIDs.contains(row.id) { continue }" in flat_body
            )
    check(bool(changed_checks) and all(changed_checks),
          "updateRows accepts changedRowIDs and skips unchanged rows",
          f"matching updateRows bodies={len(changed_checks)}")
    check("changedRowIDs: Set<HMNativeRowID>? = nil" in re.sub(r"\s+", " ", controller),
          "changedRowIDs API signature present")

    # 仅高度变化默认 .inPlace：不 increment fallback、不调用 reloadRows/reloadData。
    flat_controller = re.sub(r"\s+", " ", controller)
    check("var heightsOnlyUpdateStrategy: HMNativeHeightsOnlyUpdateStrategy = .inPlace" in flat_controller,
          "heights-only update strategy defaults to .inPlace")
    check("var heightsOnlyInPlaceUpdateCount = 0" in flat_controller
          and "var heightsOnlyFallbackCount = 0" in flat_controller,
          "height-only in-place/fallback counters exist and start at zero")

    # sectionViewUpdater 注入：controller 暴露同名属性，configureCell 在 cell.configure 前透传，并保留 reveal 回放。
    updater_sig = ("var sectionViewUpdater: ((UIView, HMNativeRowSection.Payload, UUID?, CGSize, "
                   "@escaping (HMNativeRowAction) -> Void) -> Bool)?")
    check(updater_sig in flat_controller, "controller exposes sectionViewUpdater injection")
    flat_ds = re.sub(r"\s+", " ", data_source)
    upd_idx = flat_ds.find("cell.sectionViewUpdater = sectionViewUpdater")
    cfg_idx = flat_ds.find("cell.configure(layout: layout")
    reveal_idx = flat_ds.find("cell.applyReveal(reveal, sectionID: nil)")
    check(0 <= upd_idx < cfg_idx and reveal_idx > cfg_idx,
          "configureCell injects sectionViewUpdater before configure and still replays reveal",
          f"updater@{upd_idx}, configure@{cfg_idx}, reveal@{reveal_idx}")

    # fontScale：controller 暴露注入属性；所有 HMNativeRowHeightCalculator.layout 调用必须带 fontScale，
    # 预计算/缓存命中必须校验 fontScale，避免字号≠1 时行高按 1 测量而视图按实际 scale 渲染。
    check("var fontScale: CGFloat = 1" in flat_controller,
          "controller exposes fontScale injection")
    layout_calls = re.findall(r"HMNativeRowHeightCalculator\.layout\([^)]*\)", re.sub(r"\s+", " ", vc_code))
    check(len(layout_calls) >= 3 and all("fontScale: fontScale" in call for call in layout_calls),
          "all controller layout calls pass fontScale",
          f"calls={len(layout_calls)}")
    check("abs(precomputed.fontScale - fontScale) <= 0.0001" in flat_controller
          and "abs(cached.fontScale - fontScale) <= 0.0001" in flat_controller
          and "makeRowLayout(for: row, viewportWidth: width, precomputed: update.precomputed" in flat_controller,
          "precomputed/layoutsByID hits validate fontScale")

    def case_segment(body: str, label: str) -> str:
        marker = "case ." + label + ":"
        start = body.find(marker)
        if start < 0:
            return ""
        rest = body[start + len(marker):]
        nxt = re.search(r"\bcase \.[A-Za-z_][A-Za-z0-9_]*:", rest)
        return rest[:nxt.start()] if nxt else rest

    strategy_bodies = [(h, b, line) for h, b, line in bodies
                       if "heightsOnlyUpdateStrategy" in b and "case .inPlace:" in b]
    check(len(strategy_bodies) >= 2, "height-only strategy switch bodies found",
          f"found {len(strategy_bodies)}")
    inplace_clean = True
    fallback_reload_rows_present = 0
    fallback_reload_data_present = 0
    for _header, body, start_line in strategy_bodies:
        in_place = case_segment(body, "inPlace")
        if ("heightsOnlyFallbackCount" in in_place or "reloadRows(" in in_place
                or "reloadData()" in in_place):
            inplace_clean = False
        reload_rows = case_segment(body, "reloadRows")
        reload_data = case_segment(body, "reloadData")
        if "heightsOnlyFallbackCount += 1" in reload_rows:
            fallback_reload_rows_present += 1
        if "heightsOnlyFallbackCount += 1" in reload_data:
            fallback_reload_data_present += 1
    check(inplace_clean, ".inPlace branches do not increment fallback or call reloadRows/reloadData")
    check(fallback_reload_rows_present >= 1 and fallback_reload_data_present >= 1,
          "fallback counters live in .reloadRows/.reloadData branches",
          f"reloadRows branches={fallback_reload_rows_present}, reloadData branches={fallback_reload_data_present}")
    check("heightsOnlyInPlaceUpdateCount += 1" in re.sub(r"\s+", " ", vc_code),
          "in-place update counter increments in source")

    # 避免误读：controller 的注释/文档里允许出现 automaticDimension/diffable 等历史说明；
    # 本 replay 对行视图/控制器只审 mask_swift 之后的代码 token。
    # 额外粗略源约束：所有原生 cell/view 的 class 基类/根视图都不再是 UITableViewCell 自动撑高容器。
    check("UITableView.automaticDimension" not in re.sub(r"\s+", " ", vc_code),
          "controller: no UITableView.automaticDimension code token")

    # build 142：原生固定高度表/Cell/控制器的模拟器 UIKit 行为测试（CI test job 编译运行；Windows 无 swiftc）。
    # 只做存在性/覆盖 token 契约；真正布局断言仍以 XCTest CI 结果为准。
    table_test_path = ROOT / "HarnessMobileTests" / "HMNativeTableControllerTests.swift"
    table_test_raw = read(table_test_path)
    table_test_code = mask_swift(table_test_raw)
    table_test_tokens = [
        "final class HMNativeTableControllerTests",
        "UIWindow(",
        "rectForRow(at:",
        "cellForRow(at:",
        "sectionViewFactory",
        "sectionViewUpdater",
        "emptyStateViewFactory",
        "heightsOnlyInPlaceUpdateCount",
        "heightsOnlyFallbackCount",
        "estimatedHeightForRowAt",
        "contentSize",
    ]
    missing_tokens = [t for t in table_test_tokens if t not in table_test_code]
    table_test_cases = len(re.findall(r"(?m)^\s*func test[A-Za-z0-9_]+\s*\(", table_test_code))
    table_test_lines = len(table_test_raw.splitlines())
    check(
        table_test_path.is_file()
        and not missing_tokens
        and 6 <= table_test_cases <= 10
        and table_test_lines < MAX_LINES,
        "native table controller UIKit XCTest covers fixed-height ledger/reuse/in-place/append/empty-state",
        f"missing={missing_tokens}, cases={table_test_cases}, lines={table_test_lines}",
    )
    forbidden_test_deps = [
        token for token in ("NodeHost", "AppSettings", "ChatStore", "import SwiftUI")
        if token in table_test_code
    ]
    check(
        not forbidden_test_deps,
        "native table controller XCTest stays unhosted (no app/Node/store/SwiftUI dependency)",
        f"hits={forbidden_test_deps}",
    )

    # build 142 真机 P0：空态 SwiftUI hosting VC 的 view 会被挂进表格 cell，属于 listController 的视图层级；
    # UIKit 要求子 VC 的 parent 必须是实际承载其视图的 VC（listController），否则空会话首屏直接
    # "child view controller should have parent view controller" 崩溃。此不变量防回归。
    host_code = read(ROOT / "HarnessMobile" / "HMNativeTimelineHostViewController.swift")
    check(
        "listController.addChild(hosting)" in host_code
        and "hosting.didMove(toParent: listController)" in host_code
        and not re.search(r"(?m)^\s*addChild\(hosting\)", host_code)
        and not re.search(r"hosting\.didMove\(toParent:\s*self\)", host_code),
        "empty-state hosting VC is parented to listController (not host VC) to satisfy UIKit containment",
    )
    # build 142 审计修复：空态宿主内容刷新 / stale view 清理 / 141 事件链复用 / 滚动门禁 / 异步 inset 等。
    bridge_raw = read(HM / "ChatView+NativeTimeline.swift")
    cell_raw = read(HM / "HMNativeRowCell.swift")
    uikit_raw = read(HM / "ChatView+UIKitTimeline.swift")
    member_raw = read(HM / "HMNativeProcessMemberViews.swift")
    rowmodel_raw = read(HM / "HMNativeRowModel.swift")
    mapper_raw = read(HM / "HMNativeOfficialFlowMapper.swift")
    check(
        "let makeEmptyStateContent" in host_code
        and "hosting.rootView = newInput.makeEmptyStateContent()" in host_code
        and "makeEmptyStateContent: makeEmptyContent" in bridge_raw
        and "UIHostingController<AnyView>" in bridge_raw,
        "empty-state hosting rootView refreshes from input (welcome/remote-ready state is not frozen)",
    )
    check(
        "cell.removeEmptyStateViewIfNeeded()" in host_code
        and "func reuseOrMountEmptyState" in cell_raw
        and "existing.frame = contentContainer.bounds" not in cell_raw,
        "empty-state cell always re-asks current hosting factory; stale removed hosting view cannot be re-mounted",
    )
    check(
        "func uikitTimelineKeyboardEvents<Base: View>" in uikit_raw
        and "private func uikitTimelineKeyboardEvents" not in uikit_raw
        and "uikitTimelineKeyboardEvents(uikitTimelineStateEvents(uikitTimelineBaseEvents(base)))" in bridge_raw
        and "uikitTimelineBaseEvents(base)" in bridge_raw,
        "native path reuses the 141 keyboard/base/state event chain (keyboard visibility, scene, draft, clearRunningStatusHold)",
    )
    check(
        re.search(r"if table\.isDragging \|\| table\.isDecelerating \{", host_code) is not None
        and re.search(r"if table\.isTracking \|\| table\.isDragging", host_code) is None,
        "scroll rebuild gate uses dragging/deceleration only (tracking alone has no guaranteed end callback)",
    )
    check(
        "self?.listController.updateInsets(bottomObstruction: bottomObstruction" in host_code
        and "scheduleHeaderReveal(distance)" in host_code
        and "Timer(timeInterval: 1.0, repeats: true)" in host_code
        and "selector: #selector(runningTimerFired)" not in host_code,
        "insets/header reveal are deferred out of SwiftUI stack; shared timer no longer retain-cycles the host",
    )
    check(
        "bodyView.onOpenLink = { url in HMNativeSectionViewFactory.openLink(url) }" in member_raw
        and "bodyView.onCopyCode = { text in HMNativeSectionViewFactory.copyCode(text) }" in member_raw,
        "reasoning markdown links/copy route through host link policy + copy feedback",
    )
    check(
        "var needsDetailLoad: Bool = false" in rowmodel_raw
        and "needsDetailLoad: stepExpanded && !step.detailAvailable && !step.detailLoading" in mapper_raw
        and "if case .activityGroup(let group) = section.payload, group.isExpanded" in host_code,
        "expanded non-official activity steps trigger deduped detail loading",
    )
    check(
        "(columnWidth - thumb) / 2" in rowmodel_raw,
        "assistant 3-column image grid centers 80pt tiles within LazyVGrid flexible columns",
    )
    policy_raw = read(HM / "HMChatTimelinePolicy.swift")
    controller_raw = read(HM / "HMNativeTimelineTableController.swift")
    scrolling_raw = read(HM / "HMNativeTimelineTableController+Scrolling.swift")
    mapper_code = read(HM / "HMNativeTimelineModelMapper.swift")
    chrome_raw = read(HM / "HMNativeRowChromeViews.swift")
    check(
        "CGImagePropertyPixelWidth" in mapper_code
        and "resolvedPixelSize(width: attachment.width" in mapper_code
        and "placeholder.isHidden = currentImage != nil" in chrome_raw
        and "case .loading, .ready:" in chrome_raw,
        "sent-image first frame derives real pixel size; pending/failed image shows placeholder instead of blank",
    )

    # 分别核对请求、重建、提交和兜底，避免另一条路径里出现同名 token 掩盖回归。
    def flat_bodies(masked: str) -> dict[str, str]:
        return {header.partition("(")[0].strip(): " ".join(body.split())
                for header, body, _ in function_bodies(masked)}

    host_masked = mask_swift(host_code)
    host_funcs = flat_bodies(host_masked)
    table_funcs = flat_bodies(controller)
    scroll_funcs = flat_bodies(scrolling)
    policy_funcs = flat_bodies(mask_swift(policy_raw))
    load = host_funcs.get("runHistoryLoad", "")
    rebuild = host_funcs.get("performRebuild", "")
    target = host_funcs.get("currentHistoryTarget", "")
    wait = host_funcs.get("beginHistoryCommitWait", "")
    committed = host_funcs.get("didCommitStructuralUpdate", "")
    fallback = host_funcs.get("scheduleHistoryOutcomeFallback", "")
    reset = host_funcs.get("resetHistoryLoad", "")
    finish = host_funcs.get("finishHistoryLoadOutcome", "")
    remote = flat_bodies(mask_swift(read(HM / "RemoteHistoryStore.swift")))
    local = read(HM / "ChatStore+History.swift").partition("func loadOlderHistory()")[2].partition("let reply =")[0]
    check(
        "limit: 100, beforeSeq: before, thin: false" in remote.get("loadOlder", "")
        and "limit: 50, beforeSeq: before" in remote.get("stageOlderJumpPage", "")
        and '"maxMessages": 500' in local and '"turnWindow": ["minMessages": 80, "minTurns": 4]' in local,
        "older requests retain process data, keep jump batches separate and use bounded local turn windows",
    )
    report = scroll_funcs.get("reportHistoryLoadOutcome", "")
    evaluate = scroll_funcs.get("evaluatePrefetchIfNeeded", "")
    pump = scroll_funcs.get("schedulePrefetchPumpIfNeeded", "")
    flush = table_funcs.get("flushPending", "")
    check(
        "canManualLoadOlder" in policy_raw
        and "canManualLoadOlder: hasMoreHistory" in scrolling_raw
        and "let progress = HistoryLoadContext.policyProgress(progressed: pending.progressed, addedRows: addedRows," in finish
        and "deferred: pending.deferredByStoreBusy || input.isOlderHistoryStoreBusy())" in finish
        and "listController.reportHistoryLoadOutcome(addedRows: progress," in finish
        and "hasError: !reason.isEmpty, hasMore: hasMore" in finish
        and "policy.notePrefetchCompleted(addedRows: addedRows, hasError: hasError, hasMore: hasMore" in report
        and "guard policy.canAutoPrefetch else { return }" in report and "!addedRows" not in report
        and "schedulePrefetchPumpIfNeeded(after: max(0, policy.nextPrefetchAllowedAt - now))" in report,
        "manual retry remains available, successful short pages refill and empty pages use real backoff",
    )
    check(
        "historyLoadTask != nil || jumpOriginalTargetID != nil" in host_masked
        and "listController.geometry.index(of: oldest) == nil" in host_masked
        and "!historyRequestBlocked" in load and "!input.jumpIsLoadingOlder()" in load
        and "delegate?.historyRequestBlocked != true" in scroll_funcs.get("makeMetrics", "")
        and "listController.cancelPrefetchPump()" in load and "listController.cancelPrefetchPump()" in reset
        and "cancelPrefetchPump()" in scroll_funcs["prepareForSessionReset"] and "pendingRevealRows.removeAll()" in scroll_funcs["cancel"]
        and "cancelPrefetchPump()" in scroll_funcs["cancel"] and 0 < table_funcs["applyRows"].find("pendingRevealRows.removeAll() desiredRevealByMessage = initialReveals") < table_funcs["applyRows"].find("pendingStructural = PendingStructuralUpdate") and "async" not in table_funcs["applyRows"],
        "host single flight covers commit and deep jump, session reset and teardown cancel queued prefetch",
    )
    check(
        "let wantsHistory = policy.prefetchArmed || offsetDelta > HMChatScrollPolicy.directionEpsilon"
        in scroll_funcs.get("makeMetrics", "")
        and "canLoadOlder: wantsHistory && hasMoreHistory" in scroll_funcs.get("makeMetrics", "")
        and "if target > current { policy.noteUserScrolledTowardTop() }" in scroll_funcs.get("handleAccessibilityPageRequest", "")
        and "policy.noteUserScrolledTowardTop()" in scroll_funcs.get("scrollViewShouldScrollToTop", "")
        and "prefetchArmed = false" in policy_funcs.get("noteJumpStarted", ""),
        "native prefetch requires browsing toward history, including VoiceOver and status bar, not jump landing",
    )
    check(
        "guard prefetchPumpTask == nil" in pump and "Task.sleep(for: .seconds(delay))" in pump
        and "!Task.isCancelled" in pump and "self.prefetchPumpTask = nil self.evaluatePrefetchIfNeeded()" in pump
        and "!isUserScrolling" not in evaluate + pump and "policy.prefetchDelay(metrics)" in evaluate
        and "policy.takePrefetchCommand(metrics)" in evaluate and "if isUserScrolling ||" in flush
        and "evaluatePrefetchIfNeeded()" in flush,
        "one cancellable deadline rechecks committed geometry and restored availability even during scrolling",
    )
    check(
        "completedHistoryPages < Self.prefetchPageLimit" in policy_raw
        and "completedHistoryPages += 1" in policy_funcs.get("notePrefetchCompleted", "")
        and all("completedHistoryPages = 0" in policy_funcs.get(name, "") for name in
                ("handleDragBegan", "noteManualPrefetchRetry", "resetForSessionChange", "noteHistoryReloaded"))
        and "guard canAutoPrefetch, !pullArmed" in policy_funcs.get("prefetchDelay", "")
        and "Self.distanceFromTop(m) >= 0" in policy_funcs.get("prefetchDelay", "")
        and "guard prefetchDelay(m) == 0" in policy_funcs.get("takePrefetchCommand", "")
        and all("takePrefetchCommand(m)" in policy_funcs.get(name, "") for name in ("handleScrolled", "handleSettled")),
        "rolling, settled and synthetic requests share the budget, pull exclusion, runway and throttle",
    )
    bar = flat_bodies(mask_swift(mapper_code)).get("historyBarModel", "")
    check(
        "mode = .button" not in bar and "else { mode = .transparentPlaceholder }" in bar
        and "mode = .armed" in bar and "mode = .error" in bar
        and "if !manual { historySpinnerDelay = Task" in load and ".milliseconds(250)" in load
        and "historySpinnerDelay?.cancel()" in reset and "self.historySpinnerDelay?.cancel()" in load
        and "oldBar.mode == .transparentPlaceholder" in rebuild and "bar.mode == .loading" in rebuild
        and "bundle.cache[.historyBar] = previous" in rebuild and "bundle.changedIndices.removeLast()" in rebuild,
        "idle history is transparent, only automatic loading debounces its spinner and retains the placeholder token",
    )
    check(
        "let messageIDsBefore: Set<HMNativeRowID>" in host_masked
        and "!bundle.models.elementsEqual(listController.geometry.items, by: { $0.id == $1 })" in rebuild
        and "if structureChanged || firstBuild || sessionChanged || listController.pendingStructural != nil" in rebuild
        and "lastBuiltMessageIDs = Set(bundle.models.lazy.compactMap { $0.messageUUID != nil ? $0.id : nil })" in rebuild
        and "lastBuiltOldestMessageID = bundle.models.last(where: { $0.messageUUID != nil })?.id" in rebuild
        and 0 <= load.find("let oldestBefore = lastBuiltOldestMessageID")
        < load.find("let messageIDsBefore = lastBuiltMessageIDs") < load.find("await input.loadOlderPageAsync")
        < load.find("self.currentHistoryTarget(oldestBefore: oldestBefore, messageIDsBefore: messageIDsBefore)")
        and "oldestBefore: oldestBefore, messageIDsBefore: messageIDsBefore, targetOldest: target" in load,
        "history requests snapshot visible message IDs before awaiting the page and retain both baselines",
    )
    check(
        "guard let oldestBefore, let target = lastBuiltOldestMessageID," in target
        and "target != oldestBefore, !messageIDsBefore.contains(target) else { return nil } return target" in target
        and "if target != nil { self.beginHistoryCommitWait() } else { self.scheduleHistoryOutcomeFallback() }" in load
        and "pending.targetOldest == nil, let target = currentHistoryTarget(" in rebuild
        and "oldestBefore: pending.oldestBefore, messageIDsBefore: pending.messageIDsBefore" in rebuild
        and "pendingHistoryOutcome?.targetOldest = target beginHistoryCommitWait()" in rebuild,
        "both page arrival orders reject unchanged, missing and previously visible oldest messages",
    )
    check(
        "func didCommitStructuralUpdate()" in controller.partition("extension HMNativeTimelineTableControllerDelegate")[0]
        and "func didCommitStructuralUpdate() {}" in controller
        and table_funcs.get("applyStructural", "").endswith(
            "reportScrollingStateIfNeeded() delegate?.didCommitStructuralUpdate() }")
        and "guard let target = pendingHistoryOutcome?.targetOldest," in committed
        and "listController.rows.contains(where: { $0.id == target }) else { return }" in committed
        and committed.endswith("finishHistoryLoadOutcome(addedRows: true) }"),
        "structural commit notifies the host last and releases the history lock only for the committed target",
    )
    check(
        "private func beginHistoryCommitWait()" in host_masked
        and "historyOutcomeFallbackTask?.cancel()" in wait
        and wait.endswith("didCommitStructuralUpdate() }")
        and "historyCommitWaitTask" not in host_masked
        and "Task.sleep(for: .milliseconds(50))" not in host_masked
        and not any(token in wait + committed for token in ("Task {", "Task.sleep", "asyncAfter", "0..<60")),
        "already committed pages finish immediately and deferred commits have no polling or three-second unlock",
    )
    check(
        "else if structureChanged || listController.pendingStructural != nil" in rebuild
        and "else if let pending = pendingHistoryOutcome, let target = pending.targetOldest," in rebuild
        and "!lastBuiltMessageIDs.contains(target)," in rebuild
        and "!listController.rows.contains(where: { $0.id == target })" in rebuild
        and "if let replacement = currentHistoryTarget(oldestBefore: pending.oldestBefore," in rebuild
        and "pendingHistoryOutcome?.targetOldest = replacement" in rebuild
        and "finishHistoryLoadOutcome(addedRows: false)" in rebuild,
        "a newer structure retargets pending history, an evicted page with no replacement counts as empty",
    )
    check(
        "Task.sleep(for: .milliseconds(250))" in fallback
        and "let pending = self.pendingHistoryOutcome, pending.targetOldest == nil else { return }" in fallback
        and "if self.rebuildScheduled || self.input?.oldestVisibleMessageID != self.lastBuiltOldestMessageID "
            "{ self.scheduleHistoryOutcomeFallback() return } self.finishHistoryLoadOutcome(addedRows: false)" in fallback,
        "empty-page fallback waits for pending rebuilds and oldest-message changes, even with equal row counts",
    )
    check(
        "resetHistoryLoad()" in host_funcs.get("tearDown", "")
        and "resetHistoryLoad()" in host_funcs.get("applyInput", "").partition("if sessionChanged {")[2]
        and "lastBuiltOldestMessageID = nil" in reset and "lastBuiltMessageIDs.removeAll()" in reset
        and "historyLoadSerial &+= 1" in reset and "historyLoadTask?.cancel()" in reset
        and all(token in reset and token in finish for token in (
            "historyLoadTask = nil", "pendingHistoryOutcome = nil",
            "historyOutcomeFallbackTask?.cancel()", "historyOutcomeFallbackTask = nil")),
        "teardown and session switches invalidate history snapshots and completion clears all pending state",
    )
    check(
        "func clearCachedReveal(messageID: UUID)" in controller_raw
        and "let state = revealCoordinator.updateMessage(" in rebuild
        and "if state == nil { listController.clearCachedReveal(messageID: messageID) }" in rebuild,
        "settled/untracked messages clear stale partial reveal caches (no permanently hidden old content)",
    )
    check(
        "revealSettled = revealSettledByID[mid] ?? !isStreamingMessage" in code_of("HMNativeStoreRowAdapter.swift")
        and "for index in bundle.changedIndices" in rebuild and "token.revealSettled = afterSettled" in rebuild
        and 0 < rebuild.find("if token.revealSettled != afterSettled") < rebuild.find("input.makeSingleRow(")
        and rebuild.count("input.makeSingleRow(") == 1 and "changedLayouts[row.id] = pair.layout" in rebuild,
        "new historical messages skip redundant settle patches while existing transitions still rebuild one row",
    )
    system_raw = read(HM / "HMNativeRowSystemViews.swift")
    check(
        "view.isHidden = !show" in system_raw
        and "view.isHidden = true" in system_raw
        and "if let hiddenCheck" not in system_raw,
        "history-bar icons are hidden (not just zero-framed) when not in the current mode (no stray yellow half-triangle)",
    )
    rowlayout_test_raw = read(ROOT / "HarnessMobileTests" / "HMNativeRowLayoutTests.swift")
    check(
        "let centeredOuterLeading = max(0, (viewportWidth - columnOuter) / 2)" in rowmodel_raw
        and "return (centeredOuterLeading + contentGutter, max(1, columnOuter - contentGutter * 2))" in rowmodel_raw
        and "testContentColumnIncludesGutterAndCentersReadableWidth" in rowlayout_test_raw,
        "content column includes the 16pt gutter in contentLeadingX (matches legacy uikitColumn; no left shift)",
    )
    check(
        "for (col, _) in row.enumerated()" in rowmodel_raw
        and "testExpandedUserImageGridWrapsEveryThreeItemsInsideBubbleWidth" in rowlayout_test_raw,
        "expanded user image grid uses local column indices so the 4th+ images wrap inside the bubble",
    )
    check(
        "let buttonY = (bounds.height - 44) / 2" in chrome_raw
        and "copyButton.frame.origin = CGPoint(x: x, y: buttonY)" in chrome_raw
        and "usageButton.frame.origin = CGPoint(x: x, y: buttonY)" in chrome_raw
        and "timeLabel.frame.origin = CGPoint(x: x, y: (bounds.height - timeLabel.bounds.height) / 2)" in chrome_raw,
        "footer copy/usage/time re-center vertically on actual bounds after configure (time no longer drawn above the 28pt row)",
    )
    make_input = flat_bodies(mask_swift(bridge_raw)).get("makeInput", "")
    check(
        "let oldestVisibleMessageID: HMNativeRowID?" in host_masked
        and "for case .message(let id) in plan.items.reversed() { oldestVisibleMessageID = HMNativeRowID.message(id) break }" in make_input
        and "oldestVisibleMessageID: oldestVisibleMessageID" in make_input
        and "visibleRowCount" not in host_masked + make_input and "lastBuiltRowCount" not in host_masked
        and "let historyRowsArrived = input.oldestVisibleMessageID != lastBuiltOldestMessageID" in rebuild
        and "let historyLoadInFlight = historyLoadTask != nil" in rebuild
        and "!(historyRowsArrived && historyLoadInFlight)" in rebuild,
        "scroll-time rebuild requires a history load and an oldest-message change, ignoring streaming and chrome rows",
    )
    gate = table_funcs.get("canApplyStructural", "")
    rolling = gate.partition("if isUserScrolling {")[2].partition("if jumpSession != nil")[0]
    check(
        "tableView.isTracking || tableView.isDragging || tableView.isDecelerating" in controller
        and "guard insertOnly, abs(tableView.bounds.height - appliedBoundsHeight) <= 0.5 else { return false }" in rolling
        and "if tableView.isDecelerating && !allowsHistoryInsertWhileDecelerating { return false }" in rolling
        and "guard distanceFromTop() >= -0.5 else { return false }" in rolling
        and "guard policy.mode == .browsing else { return false }" in rolling
        and "guard layouts.first?.fontScale == fontScale, pending.following != true" in rolling
        and "return decelerationInsertIsLayoutNeutral(newRows: pending.rows)" in rolling
        and "&& scrollInsertKeepsSurvivorHeights(pending)" in rolling,
        "drag and deceleration both require browsing, stable bounds and anchor-neutral inserts; top overscroll still defers",
    )
    isolate = scroll_funcs.get("isolatedHistoryInsert", "")
    check(
        "historyRowsArrived && historyLoadInFlight ? .historyAppend : .replace" in rebuild
        and "pending.reason == .historyAppend" in isolate and "pending.following == nil" in isolate
        and "pending.rows.lastIndex(where: { $0.id == rows[end - 1].id })" in isolate
        and "older.allSatisfy({ $0.messageUUID != nil && geometry.index(of: $0.id) == nil })" in isolate
        and "var appended = rows appended.insert(contentsOf: older, at: end)" in isolate
        and "for row in older { layouts[row.id] = pending.precomputed[row.id] }" in isolate
        and "!pending.waitsForIdle || !isUserScrolling" in flush
        and "else if let insert = isolatedHistoryInsert(pending), canApplyStructural(insert) { "
            "pendingStructural?.waitsForIdle = true applyStructural(insert," in flush
        and "if pendingStructural == nil { pendingRowUpdates = pendingRowUpdates.filter" in table_funcs.get("applyStructural", ""),
        "mixed streaming and final-page changes commit only new older messages first and retain the full pending snapshot",
    )
    check(
        "geo.items[index] == .historyBar ? index - 1 : index" in table_funcs.get("readingAnchorRowIndex", "")
        and "previousOffset > currentMaxOffsetY() + 0.5, distanceFromTop() >= -0.5 { scheduleFlush() }"
        in scroll_funcs.get("scrollViewDidScroll", ""),
        "tall history bar cannot become the prepend anchor, rebound schedules a flush on reentry",
    )
    adapter_raw = read(HM / "HMNativeStoreRowAdapter.swift")
    check(
        "func matches(_ other: HMNativeRowCacheToken, ignoringTopGap: Bool = false) -> Bool" in adapter_raw
        and "cached.token.matches(token, ignoringTopGap: isMessageItem)" in adapter_raw
        and "let topGap: CGFloat = isMessageItem ? (previousCache[rowID]?.model.topGap ?? planTopGap) : planTopGap" in adapter_raw
        and "case .loading, .hidden, .transparentPlaceholder, .armed, .button, .end:" in rowmodel_raw
        and "case .loading: return CGSize(width: width, height: 36)" not in rowmodel_raw,
        "history page append freezes existing message topGaps (even across remaps) and keeps history-bar loading height stable (true pure inserts)",
    )
    check(
        "func scrollInsertKeepsSurvivorHeights(_ pending: PendingStructuralUpdate) -> Bool" in scrolling_raw
        and "&& scrollInsertKeepsSurvivorHeights(pending)" in rolling,
        "drag/deceleration history inserts are rejected if any surviving refreshed row changes height (no reloadData while scrolling)",
    )
    check(
        "let frozenTopGap = rowCache[.message(messageID)]?.model.topGap" in rebuild
        and "let topGap = frozenTopGap ?? plan.topGaps[.message(messageID)] ?? 0" in bridge_raw
        and "refresh: existing.refresh.union(mergedRefreshRowIDs).union(Set(precomputedLayouts.keys))" in controller_raw
        and "refresh: mergedRefreshRowIDs.union(Set(precomputedLayouts.keys))" in controller_raw,
        "settle single-row patches keep frozen topGap and applyRows treats precomputed rows as refreshed (guard/execute stay consistent)",
    )
    apply_rows = table_funcs.get("applyRows", "")
    check(
        0 <= apply_rows.find("let clean = deduplicatedRows(rows)")
        < apply_rows.find(r"let incomingIDs = Set(clean.map(\.id))")
        < apply_rows.find("pendingRowUpdates = pendingRowUpdates.filter { !incomingIDs.contains($0.key) }")
        < apply_rows.find("if let existing = pendingStructural")
        < apply_rows.find("pendingStructural = PendingStructuralUpdate(")
        and "let supersededIDs = incomingIDs.intersection(pendingRowUpdates.keys)" in apply_rows
        and "refreshRowIDs.union(supersededIDs)" in apply_rows
        and 0 <= apply_rows.find("existing.precomputed.filter { reason != .reloadAll && incomingIDs.contains($0.key) && !mergedRefreshRowIDs.contains($0.key) }")
        < apply_rows.find("for (id, layout) in precomputedLayouts")
        and "pendingRowUpdates = pendingRowUpdates.filter { newGeo.index(of: $0.key) != nil }" in table_funcs.get("applyStructural", ""),
        "structural enqueue evicts older covered patches and stale layouts while later patches survive until flush",
    )
    protocol_raw = read(HM / "ConversationStoreProtocol.swift")
    remote_timeline_raw = read(HM / "RemoteConversationStore+HistoryTimeline.swift")
    check(
        "var isOlderHistoryStoreBusy: Bool { get }" in protocol_raw
        and "var isOlderHistoryStoreBusy: Bool { isLoadingOlderHistory }" in protocol_raw
        and "isLoadingOlderHistory || !pendingBusySends.isEmpty || busySendInFlight" in protocol_raw
        and "olderLoadInFlight || history.isLoadingOlder || history.isLoading || history.isRefreshing"
        in remote_timeline_raw
        and "!input.isOlderHistoryStoreBusy()" in load
        and "currentStore.hasMoreHistory && !currentStore.isOlderHistoryStoreBusy" in make_input
        and "isOlderHistoryStoreBusy: { currentStore.isOlderHistoryStoreBusy }" in make_input,
        "remote refresh/load busy is distinct from an empty older page (no false backoff/pause)",
    )
    check(
        "deferredByStoreBusy: Bool" in host_masked
        and "let receipt = HistoryLoadContext.Receipt()" in load
        and "HistoryLoadContext.$receipt.withValue(receipt)" in load
        and "let busyAtReturn = input.isOlderHistoryStoreBusy() || receipt.deferred" in load
        and "deferredByStoreBusy: busyAtReturn" in load
        and "let progress = HistoryLoadContext.policyProgress(progressed: pending.progressed, addedRows: addedRows," in finish
        and "pending.deferredByStoreBusy || input.isOlderHistoryStoreBusy()" in finish
        and "listController.cancelPrefetchPump()" in finish
        and "listController.schedulePrefetchPumpIfNeeded(after: 0.25)" in finish,
        "mid-flight refresh/cancel is recorded as busy, not an empty page, and retries after store clears",
    )
    check(
        "case .transparentPlaceholder:" in system_raw
        and 'accessibilityLabel = "加载更早的消息"' in system_raw
        and "accessibilityTraits = .button" in system_raw
        and "override func accessibilityActivate() -> Bool" in system_raw
        and "case .transparentPlaceholder, .armed, .button:" in system_raw
        and "action(.loadOlderHistory)" in system_raw
        and "case .error:" in system_raw and "action(.retryLoadOlderHistory)" in system_raw,
        "transparent history bar keeps a VoiceOver load action; error activation retries",
    )
    armed_fn = scroll_funcs.get("applyPullArmedPresentation", "")
    check(
        "listController.applyPullArmedPresentation(armed)" in host_masked
        and "applyPullArmedPresentation(armed)" in host_funcs.get("didChangePullArmed", "")
        and "pendingStructural == nil" in armed_fn and "bar.mode == .transparentPlaceholder || bar.mode == .armed" in armed_fn
        and "abs(layout.rowHeight - layouts[idx].rowHeight) <= 0.5" in armed_fn
        and "rows[idx] = newRow" in armed_fn and "layouts[idx] = layout" in armed_fn
        and "configureCell(cell, at: idx)" in armed_fn
        and not any(token in armed_fn for token in ("reloadData", "reloadRows", "setContentOffset", "applyRows", "flushPending")),
        "pull-armed capsule updates the visible history bar in place during drag (same 32pt height, no table/offset writes)",
    )

    # 明确本脚本的边界：它不是编译器，也不是布局运行时。
    print("--")
    print("Scope note: source-contract replay only; Swift compile and UIKit layout need the XCTest CI job.")
    print(f"native_timeline_replay summary: {PASS} passed, {FAIL} failed")
    if FAILURES:
        print("FAILURES:")
        for item in FAILURES:
            print(" - " + item)
        return 1
    print("ALL NATIVE TIMELINE REPLAY CHECKS PASSED")
    return 0


if __name__ == "__main__":
    sys.exit(main())
