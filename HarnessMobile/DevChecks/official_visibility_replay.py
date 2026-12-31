#!/usr/bin/env python3
"""build 124 真机反馈回放：折叠/关过程时「助手最终回复消失 + 大片空白」。

纯逻辑镜像 HarnessMobile/ChatOfficialVisibility.swift 与
ChatView+Timeline.officialContext / timelineRowsContent / timelineRowsList / timelineRows 的判定，
并做源码不变量检查（不替代 Swift 真编译）。用户 18:42/18:46/18:56/19:01 真机证据：
「显示工作过程」关闭（switchOn=false）+「收起后显示的回复=仅最终回答」（folded=.final）时，
隐藏过滤结果为空 → 该 turn 所有 assistant 行 EmptyView（header 也只挂在可见 assistant 行上）
→ 只剩 user 气泡 + 空白。空白来自隐藏行仍被 ForEach 产出（VStack 行距）与陈旧行几何。
"""
from __future__ import annotations

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TIMELINE = ROOT / "HarnessMobile" / "ChatView+Timeline.swift"
SNAPSHOT = ROOT / "HarnessMobile" / "ChatTimelineSupport.swift"
HELPER = ROOT / "HarnessMobile" / "ChatOfficialVisibility.swift"
ATTACHMENTS = ROOT / "HarnessMobile" / "RemoteConversationStore+Attachments.swift"
MAPPER = ROOT / "HarnessMobile" / "RemoteHistoryUIMapper.swift"
FLOW_GAP = 16.0
PART = 16
MAX_ROWS = 48


# ---------------------------------------------------------------------------
# 纯逻辑镜像：ChatOfficialVisibility
# ---------------------------------------------------------------------------
def visible_assistant_ids(assistant_ids, final_reply_id, footer_row_id=None,
                          hide_non_final_replies=True):
    if not hide_non_final_replies:
        return list(assistant_ids)
    if not assistant_ids:
        return []
    if footer_row_id is not None and footer_row_id in assistant_ids:
        return [footer_row_id]
    if final_reply_id is not None and final_reply_id in assistant_ids:
        return [final_reply_id]
    return [assistant_ids[-1]]


def has_visible_content(show_core, show_header, show_prefix, show_suffix):
    return bool(show_core or show_header or show_prefix or show_suffix)


def is_contentless_assistant_row(text, image_count, shows_footer, is_streaming):
    """镜像 ChatOfficialVisibility.isContentlessAssistantRow（build 126）。"""
    if is_streaming or shows_footer or image_count > 0:
        return False
    return text.strip() == ""


def assistant_row_is_streaming(is_sending, source_seq, message_id, last_assistant_id,
                               last_message_id, role="assistant"):
    """镜像 ChatView+Timeline.officialContext 的 isStreaming 入参（仅 sourceSeq == nil 的未落盘草稿）。"""
    return (is_sending and source_seq is None and role == "assistant"
            and message_id == last_assistant_id and last_message_id == message_id)


def visible_row_ids(ids, contexts_visible):
    """渲染色入行列表/绘制登记的可见行（nil 表示 legacy 行，恒可见）。"""
    out = []
    for index, row_id in enumerate(ids):
        visible = contexts_visible[index] if index < len(contexts_visible) else None
        if visible is None or visible:
            out.append(row_id)
    return out


def render_range_closing_turn(lo, hi, turns, is_user):
    """按 turn 收尾（同一 turn 的 interleaved user 不截断）；无 turn 信息回退 role。"""
    if lo >= hi or lo >= len(turns) or lo >= len(is_user):
        return lo, hi
    count = min(len(turns), len(is_user))
    end = min(hi, count)
    if end >= count:
        return lo, end
    active_turn = None
    probe = end - 1
    while probe >= lo:
        if turns[probe] is not None:
            active_turn = turns[probe]
            break
        probe -= 1
    while end < count:
        user_row = is_user[end]
        if active_turn is not None:
            if turns[end] is not None:
                if turns[end] != active_turn:
                    break
            elif user_row:
                break
        elif user_row:
            break
        end += 1
    return lo, end


def collapse_matrix(switch_on, folded, process_open, header_present, terminal_present):
    """返回 (collapsed_completed, hide_non_final_replies) 镜像 officialContext。"""
    collapsed_completed = header_present and terminal_present and not process_open
    # 设置页契约：关闭「显示工作过程」时只保留最终回复（folded 选择器同时禁用）；
    # 打开时由「收起后显示的回复」决定（.final 才隐藏非最终）。
    hide_non_final = collapsed_completed and ((not switch_on) or folded == "final")
    return collapsed_completed, hide_non_final


def process_open_value(switch_on, mode, header_present, can_collapse, default_open, user_choice):
    if not switch_on:
        return False
    if mode == "verbose":
        return True
    if not header_present:
        return True
    if can_collapse:
        return default_open if user_choice is None else user_choice
    return default_open


def assistant_ids_by_turn(messages):
    out = {}
    for m in messages:
        if m["role"] == "assistant" and m["text"] and m.get("turn") is not None:
            out.setdefault(m["turn"], []).append(m["id"])
    return out


def footer_row_id_by_turn(messages):
    out = {}
    for m in messages:
        if (m["role"] == "assistant" and m.get("is_turn_tail") and m.get("footer")
                and m.get("turn") is not None):
            out[m["turn"]] = m["id"]
    return out


def turn_group(messages, turn):
    """位置归属：turn 的首条 user（turn==T）起，到属于别的 turn 的行之前。"""
    start = next((i for i, m in enumerate(messages)
                  if m["role"] == "user" and m.get("turn") == turn), None)
    if start is None:
        return []
    group = []
    for j in range(start, len(messages)):
        m = messages[j]
        if j > start and m.get("turn") is not None and m["turn"] != turn:
            break
        if j > start and m["role"] == "user" and m.get("turn") is None:
            break
        group.append(m)
    return group


def render_rows(messages, turn, switch_on, folded, process_open,
                header_present=True, terminal_present=True):
    """近似一次视图求值：返回 (drawn_user_ids, drawn_assistant_ids, hidden_assistant_ids)。"""
    by_turn = assistant_ids_by_turn(messages)
    ids = by_turn.get(turn, [])
    final_id = None
    for m in messages:
        if (m["role"] == "assistant" and m.get("reply_turn") == turn and m.get("is_final")):
            final_id = m.get("flow_message_id", m["id"])
    final_reply_id = final_id if final_id is not None else (ids[-1] if ids else None)
    footer_id = footer_row_id_by_turn(messages).get(turn)
    _, hide = collapse_matrix(switch_on, folded, process_open, header_present, terminal_present)
    visible = visible_assistant_ids(ids, final_reply_id, footer_id, hide)
    drawn_user, drawn_assistant, hidden = [], [], []
    for m in turn_group(messages, turn):
        if m["role"] == "user":
            drawn_user.append(m["id"])
        elif m["role"] == "assistant" and m["text"]:
            if m["id"] in ids:
                if m["id"] in visible:
                    drawn_assistant.append(m["id"])
                else:
                    hidden.append(m["id"])
            else:
                drawn_assistant.append(m["id"])  # 不在 assistantIDs → legacy/official nil context → 可见
    return drawn_user, drawn_assistant, hidden, visible


def main():
    checks = 0

    def check(name, cond):
        nonlocal checks
        if not cond:
            raise AssertionError(name)
        checks += 1
        print("PASS", name)

    # ---- 1) visibleAssistantIDs 纯逻辑 ----
    ids = ["a1", "a2", "a3"]
    check("hide=false keeps all assistant rows",
          visible_assistant_ids(ids, "a1", None, False) == ids)
    check("hide=true keeps flow final reply when it is a real row",
          visible_assistant_ids(ids, "a2", None, True) == ["a2"])
    check("hide=true prefers footer/turn-tail row over flow final (footer stays with reply)",
          visible_assistant_ids(ids, "a2", "a3", True) == ["a3"])
    check("hide=true ignores footer id not in assistantIDs and keeps flow final",
          visible_assistant_ids(ids, "a2", "stale-footer", True) == ["a2"])
    check("hide=true ignores footer+flow ids not in assistantIDs and falls back to last",
          visible_assistant_ids(ids, "draft-uuid", "draft-footer", True) == ["a3"])
    check("hide=true falls back to last assistant row when finalReplyID is nil",
          visible_assistant_ids(ids, None, None, True) == ["a3"])
    check("hide=true with single row never hides it even if flow id mismatches",
          visible_assistant_ids(["only"], "stale", "stale-footer", True) == ["only"])
    check("hide=true with empty assistantIDs returns empty (user-anchor branch takes over)",
          visible_assistant_ids([], "x", None, True) == [])
    check("visibleAssistantIDs never returns empty for non-empty assistantIDs under collapse",
          all(visible_assistant_ids(["a1"], fid, fid2, True)
              for fid in ["a1", "stale", None] for fid2 in ["a1", "stale", None]))
    print("PASS visibleAssistantIDs: footer -> final -> last fallback, never empty for real rows")

    # ---- 2) 设置契约矩阵：switchOn x folded x processOpen ----
    po_off = process_open_value(False, "standard", True, True, False, None)
    check("switchOn=false forces processOpen=false", po_off is False)
    collapsed, hide = collapse_matrix(False, "final", po_off, True, True)
    check("switchOn=false + folded=.final + completed => hide non-final (只保留最终回复)",
          collapsed and hide)
    check("switchOn=false + folded=.final still shows final reply row (fallback)",
          visible_assistant_ids(["a1", "a2", "a3"], "stale-flow-final", "stale-footer", hide) == ["a3"])
    collapsed, hide = collapse_matrix(False, "all", po_off, True, True)
    check("switchOn=false + folded=.all => STILL only final (设置页：关闭工作过程只保留最终回复)",
          collapsed and hide)
    check("switchOn=false + folded=.all keeps only final-reply row",
          visible_assistant_ids(["a1", "a2", "a3"], "a1", None, hide) == ["a1"])
    po_on = process_open_value(True, "standard", True, True, False, None)
    check("switchOn=true collapsed completed => processOpen=false", po_on is False)
    collapsed, hide = collapse_matrix(True, "final", po_on, True, True)
    check("switchOn=true + folded=.final + collapsed => hide non-final", collapsed and hide)
    check("switchOn=true + folded=.final + collapsed still shows final reply (fallback)",
          visible_assistant_ids(["a1", "a2", "a3"], "stale", None, hide) == ["a3"])
    collapsed, hide = collapse_matrix(True, "all", po_on, True, True)
    check("switchOn=true + folded=.all + collapsed => all replies kept", collapsed and not hide)
    check("switchOn=true + folded=.all keeps all assistant rows",
          visible_assistant_ids(["a1", "a2", "a3"], "a1", None, hide) == ["a1", "a2", "a3"])
    po_open = process_open_value(True, "standard", True, True, False, True)
    collapsed, hide = collapse_matrix(True, "final", po_open, True, True)
    check("process expanded (choice=true) => collapsedCompleted false => no hiding",
          (not collapsed) and (not hide))
    check("verbose mode forces processOpen=true",
          process_open_value(True, "verbose", True, True, False, None) is True)
    check("open/running turn (header nil) => processOpen=true",
          process_open_value(True, "standard", False, False, False, None) is True)
    collapsed, hide = collapse_matrix(True, "final", True, False, False)
    check("open turn never hides intermediate replies", (not collapsed) and (not hide))
    print("PASS switchOn x folded x processOpen matrix (settings contract: off => final only)")

    # ---- 3) 用户 18:42/18:56 场景：switchOn=false, folded=.final, 完成轮 ----
    messages = [
        {"id": "u1", "role": "user", "text": "上滑还是有问题", "turn": 1},
        {"id": "a1", "role": "assistant", "text": "收到，这条是 build 123 之后新暴露的", "turn": 1,
         "reply_turn": 1, "is_final": False},
        {"id": "a2", "role": "assistant", "text": "我先看这两处逻辑确认根因", "turn": 1,
         "reply_turn": 1, "is_final": False},
        {"id": "a3", "role": "assistant", "text": "这单优先级高于 build 124 的打字机。", "turn": 1,
         "reply_turn": 1, "is_final": True, "flow_message_id": "stale-draft-uuid",
         "is_turn_tail": True, "footer": True},
        {"id": "u2", "role": "user", "text": "你又要很快被压缩上下文了", "turn": 2},
        {"id": "b1", "role": "assistant", "text": "重要的内容都记文档了。", "turn": 2,
         "reply_turn": 2, "is_final": True, "is_turn_tail": True, "footer": True},
    ]
    drawn_user, drawn_asst, hidden, visible = render_rows(
        messages, turn=1, switch_on=False, folded="final", process_open=False)
    check("18:42 case: user bubble rendered", drawn_user == ["u1"])
    check("18:42 case: final reply rendered even when flow finalReplyID is stale",
          drawn_asst == ["a3"])
    check("18:42 case: non-final intermediate replies hidden under folded=.final",
          hidden == ["a1", "a2"])
    check("18:42 case: footer/turn-tail row is the visible one (copy+usage+time preserved)",
          visible == ["a3"] and drawn_asst == ["a3"])
    # 远程：flow 的 finalReplyID 指向较早的无 tool-call 文本 a2，footer/metadata 行是后一行 a3
    drawn_user, drawn_asst, hidden, visible = render_rows(
        messages, turn=1, switch_on=True, folded="final", process_open=False)
    check("remote footer separation: footer row (a3) preferred over flow final (a2), both text+footer visible",
          visible == ["a3"] and drawn_asst == ["a3"] and "a2" in hidden)
    # turn-nil final reply（被 assistantIDsByTurn 过滤）
    messages_nil_turn = [
        {"id": "u1", "role": "user", "text": "q", "turn": 1},
        {"id": "a1", "role": "assistant", "text": "中间过程文本", "turn": 1, "reply_turn": 1},
        {"id": "aN", "role": "assistant", "text": "最终回答", "turn": None,
         "reply_turn": 1, "is_final": True, "flow_message_id": "aN",
         "is_turn_tail": True, "footer": True},
    ]
    drawn_user, drawn_asst, hidden, visible = render_rows(
        messages_nil_turn, turn=1, switch_on=False, folded="final", process_open=False)
    check("turn-nil final reply (not in assistantIDs) rendered via legacy path",
          "aN" in drawn_asst)
    check("turn-nil final reply case keeps a real assistant row visible (no zero-row hide)",
          "a1" in drawn_asst and "aN" in drawn_asst and hidden == [])
    messages_all_nil = [
        {"id": "u1", "role": "user", "text": "q", "turn": 1},
        {"id": "aN", "role": "assistant", "text": "最终回答", "turn": None,
         "reply_turn": 1, "is_final": True, "flow_message_id": "aN",
         "is_turn_tail": True, "footer": True},
    ]
    drawn_user, drawn_asst, hidden, visible = render_rows(
        messages_all_nil, turn=1, switch_on=False, folded="final", process_open=False)
    check("assistantIDs empty: final reply still rendered (legacy/official nil context)",
          "aN" in drawn_asst and not hidden)
    print("PASS 18:42/18:56 regression: user + final reply + footer visible under off/.final")

    # ---- 4) folded=.all / expanded process 回归 ----
    drawn_user, drawn_asst, hidden, visible = render_rows(
        messages, turn=1, switch_on=True, folded="all", process_open=False)
    check("on + folded=.all + collapsed: all assistant replies visible, none hidden",
          hidden == [] and drawn_asst == ["a1", "a2", "a3"])
    drawn_user, drawn_asst, hidden, visible = render_rows(
        messages, turn=1, switch_on=False, folded="all", process_open=False)
    check("off + folded=.all: only final (footer row) visible per settings contract",
          hidden == ["a1", "a2"] and drawn_asst == ["a3"])
    drawn_user, drawn_asst, hidden, visible = render_rows(
        messages, turn=1, switch_on=True, folded="final", process_open=True)
    check("folded=.final + process expanded: all replies visible", hidden == [])
    print("PASS folded=.all / expanded process regression")

    # ---- 5) 空白：隐藏行必须从 ForEach/绘制登记过滤（不再累积 VStack 行距）----
    check("hasVisibleContent false only when all false",
          not has_visible_content(False, False, False, False)
          and has_visible_content(True, False, False, False)
          and has_visible_content(False, True, False, False)
          and has_visible_content(False, False, True, False)
          and has_visible_content(False, False, False, True))
    # 18:56 截图：user1 + 14 条隐藏 assistant 行 + user2
    hidden_count = 14
    ids_all = ["u1"] + [f"a{i}" for i in range(1, hidden_count + 1)] + ["u2"]
    ctx_all = [None] + [False] * hidden_count + [None]
    # 旧行为：ForEach 子视图 = 全部行（含隐藏行外套的 padding/onGeometryChange 视图）
    old_children = list(ids_all)
    old_hidden_children = sum(1 for c in ctx_all if c is False)
    old_blank = old_hidden_children * FLOW_GAP    # 每个隐藏子视图两侧各占一段 VStack 行距
    # 新行为：ForEach 子视图 = visible_row_ids(...)
    new_children = visible_row_ids(ids_all, ctx_all)
    new_ctx = [ctx_all[ids_all.index(c)] for c in new_children]
    new_hidden_children = sum(1 for c in new_ctx if c is False)
    new_blank = new_hidden_children * FLOW_GAP
    check("old behaviour reproduces ~224pt blank from 14 hidden rows (18:56 ~220pt)",
          old_hidden_children == 14 and abs(old_blank - 224.0) < 0.01)
    check("new behaviour: hidden rows no longer enter ForEach (children count drops by 14)",
          len(new_children) == len(old_children) - hidden_count and new_hidden_children == 0)
    check("new behaviour: hidden-row spacing blank is zero", new_blank == 0.0)
    check("visible rows preserved in order", new_children == ["u1", "u2"])
    # legacy 行（context nil）与可见行保持，只有全 false 隐藏
    ctx_mixed = [None, True, False, None, True]
    check("visibleRowIDs keeps legacy(nil) and visible(true), drops only hidden(false)",
          visible_row_ids(["u1", "x1", "x2", "u2", "x3"], ctx_mixed) == ["u1", "x1", "u2", "x3"])
    print("PASS hidden rows filtered out of ForEach: spacing-only blank is gone")

    # ---- 6) interleaved / steer user 属于同一 turn：按 turn 收尾（P1-1）----
    # turn 7: u1, a1, u2(interleaved user, turn 7), a2(final)；turn 8: u3, b1
    msgs = [
        {"id": "u1", "role": "user", "text": "q", "turn": 7},
        {"id": "a1", "role": "assistant", "text": "中间", "turn": 7},
        {"id": "u2", "role": "user", "text": "插话", "turn": 7},
        {"id": "a2", "role": "assistant", "text": "最终回答", "turn": 7,
         "is_turn_tail": True, "footer": True},
        {"id": "u3", "role": "user", "text": "下一轮", "turn": 8},
        {"id": "b1", "role": "assistant", "text": "下一轮回答", "turn": 8},
    ]
    turns = [m["turn"] for m in msgs]
    is_user = [m["role"] == "user" for m in msgs]
    lo, hi = render_range_closing_turn(0, 2, turns, is_user)     # 窗口下沿切在 interleaved user 之前
    check("interleaved: window ending before interleaved user extends past it to the turn's final reply",
          (lo, hi) == (0, 4) and "a2" in [msgs[i]["id"] for i in range(lo, hi)])
    # 旧的 role-only 规则会在 interleaved user 处停 → a2 不在渲染范围 → 折叠时只剩用户气泡
    old_stop = 2
    while old_stop < len(msgs) and not is_user[old_stop]:
        old_stop += 1
    check("old role-only rule would stop at interleaved user and lose the final reply",
          old_stop == 2 and "a2" not in [msgs[i]["id"] for i in range(0, old_stop)])
    # 窗口下沿 = u1（下一条就是 interleaved user）
    check("window ending right after first user also extends through interleaved user to final reply",
          render_range_closing_turn(0, 1, turns, is_user) == (0, 4))
    # 窗口下沿已到 a2（turn 内）→ 下一条是 turn 8 的 user → 不扩
    check("window ending at turn's last row does not swallow next turn",
          render_range_closing_turn(0, 4, turns, is_user) == (0, 4))
    # 渲染整个 turn 7 后折叠 + 开关关：user/anchor 行仍渲染，最终回复 a2 可见
    drawn_user, drawn_asst, hidden, visible = render_rows(
        msgs, turn=7, switch_on=False, folded="final", process_open=False)
    check("interleaved turn render: both users shown, final reply + footer visible, intermediate hidden",
          drawn_user == ["u1", "u2"] and drawn_asst == ["a2"] and hidden == ["a1"])
    # 不同 turn 的非 user 行（错序防御）也会停止
    turns2 = [7, 7, 8, 7, 8, 8]
    check("different-turn non-user row stops extension",
          render_range_closing_turn(0, 2, turns2, [True, False, False, False, False, False]) == (0, 2))
    # 无 turn 信息：回退按 role
    turns_none = [None] * 6
    check("all-nil turns fall back to role (stops at next user)",
          render_range_closing_turn(0, 1, turns_none, [True, False, True, False, True, False]) == (0, 2))
    # 下一轮 user 无 turn：停止
    turns_mixed = [7, 7, 7, None, 8]
    check("nil-turn next user stops extension",
          render_range_closing_turn(0, 2, turns_mixed, [True, False, False, True, True]) == (0, 3))
    print("PASS interleaved/steer user within a turn: range closes by turn, final reply included")

    # ---- 7) 窗口边界裁掉最终回复：deep-history 多页扫描 ----
    roles = []
    for _ in range(10):
        roles.append(True)
        roles.extend([False, False, False])
    check("window cut mid-turn extends render range to next user boundary",
          render_range_closing_turn(0, 2, [None] * len(roles), roles) == (0, 4))
    check("window ending at turn boundary unchanged",
          render_range_closing_turn(0, 4, [None] * len(roles), roles) == (0, 4))
    check("window reaching loaded tail unchanged",
          render_range_closing_turn(36, 40, [None] * len(roles), roles) == (36, 40))
    check("empty range unchanged",
          render_range_closing_turn(5, 5, [None] * len(roles), roles) == (5, 5))
    n_turns, per_turn = 60, 4
    turns_deep, is_user_deep = [], []
    for t in range(n_turns):
        turns_deep.append(t)
        is_user_deep.append(True)
        turns_deep.extend([t] * (per_turn - 1))
        is_user_deep.extend([False] * (per_turn - 1))
    total = len(turns_deep)
    ok = True
    max_extra = 0
    for base in range(0, total + 1, 16):
        for size in (16, 48):
            lo, hi = base, min(total, base + size)
            if lo >= hi:
                continue
            elo, ehi = render_range_closing_turn(lo, hi, turns_deep, is_user_deep)
            last_user = max(i for i in range(elo, ehi) if is_user_deep[i])
            turn_end = last_user
            while turn_end < total and not is_user_deep[turn_end]:
                turn_end += 1
            if ehi < turn_end:
                ok = False
            max_extra = max(max_extra, ehi - hi)
    check("deep-history scroll: every 16/48-row window includes final assistant row of its last user turn", ok)
    check("render-tail overshoot is bounded by one turn (<= per_turn)", max_extra <= per_turn)
    # 渲染尾与窗口尾分离（不强行同步 window，避免 expandDown 16 行粒度过冲导致连锁外扩）：
    # 一次 window.expandDown 后窗口尾最多 +16，渲染范围重新按 turn 收尾、不继续外扩（稳定）。
    win_end = 18                  # 切在 turn 中间：turn 4 的 rows 16..19，turn 5 从 row 20 开始
    lo, hi = render_range_closing_turn(0, win_end, turns_deep, is_user_deep)
    check("render tail (turn boundary) can exceed window tail (window/render tails separated)",
          (lo, hi) == (0, 20))
    win_end_after = min(total, win_end + PART)   # loadNewerPart -> window.expandDown 16
    lo2, hi2 = render_range_closing_turn(0, win_end_after, turns_deep, is_user_deep)
    check("after one expandDown extension stays bounded by one turn and never cascades to the tail",
          win_end_after == 34 and (lo2, hi2) == (0, 36) and hi2 - win_end_after <= per_turn and hi2 < total)
    drawn_user, drawn_asst, hidden, visible = render_rows(
        msgs, turn=7, switch_on=True, folded="final", process_open=False)
    check("expanded process still keeps final reply visible",
          "a2" in drawn_asst)
    print("PASS window cut mid-turn: render range closes the turn; tails separated and bounded")

    # ---- 8) 隐藏首行锚定（P1-2）：隐藏行不留陈旧 extent，锚点用首条可见行 ----
    # 窗口首行 a1 被折叠隐藏；实际可见行是 a2(final)/u2
    extents = {"a1": (100.0, 180.0), "a2": (200.0, 320.0), "u2": (360.0, 440.0)}
    old_drawn_ids = ["a1", "a2", "u2"]             # 旧：drawnIDs 包含隐藏行
    new_drawn_ids = visible_row_ids(["a1", "a2", "u2"], [False, True, None])
    # syncDrawnRows 只保留传入的已画行
    old_kept = {k: v for k, v in extents.items() if k in old_drawn_ids}
    new_kept = {k: v for k, v in extents.items() if k in new_drawn_ids}
    check("old syncDrawnRows kept stale extent of hidden first row", "a1" in old_kept)
    check("new syncDrawnRows drops hidden row's extent (anchorScreenY returns nil)",
          "a1" not in new_kept and "a2" in new_kept)
    # 上滑插入 H=400 后：上方插入的 KVO 单次补偿把 offset += H；隐藏首行 a1 实际下移 H，
    # 若仍用旧 extent(a1)=100（未更新）做 convergeAnchor，会算出 delta = -H → 把补偿抵掉 → 跳回。
    H = 400.0
    offset0, screen_y, captured = 1000.0, 100.0 - 1000.0, 100.0 - 1000.0
    offset_after_kvo = offset0 + H
    stale_extent = 100.0
    stale_delta = (stale_extent - offset_after_kvo) - captured
    check("stale hidden-row extent would converge to delta=-H and undo the up-insertion compensation",
          abs(stale_delta + H) < 0.01)
    # 新行为：隐藏行 extent 被移除 → anchoredAbove 走 observeGrowth 兜底（不影响 offset 再收敛）
    fallback_used = "a1" not in new_kept           # 等价 anchorScreenY(ofRow: window.first) == nil
    offset_fallback = offset_after_kvo             # observeGrowth cap1 已把 offset 抬回 H，未再收敛
    check("with hidden-row extent removed anchoredAbove falls back to observeGrowth (offset stays +H)",
          fallback_used and abs(offset_fallback - (offset0 + H)) < 0.01)
    # 本机尾窗上滑：锚点 override 用当前渲染范围首条可见行（不是可能隐藏的 window.first）
    override_anchor = "a2"
    anchor_extent = new_kept[override_anchor]
    screen_y2 = anchor_extent[0] - offset_after_kvo   # 插入后 a2 的屏幕位置
    delta2 = (anchor_extent[0] - offset_after_kvo) - screen_y2
    check("tail-window up-scroll anchors on first visible row (override) -> delta 0, no jump",
          abs(delta2) < 0.01 and override_anchor != "a1")
    # pinsToBottom：全隐藏范围时不再 bottom-pin（P2-5）
    all_hidden_ctx = [False, False]
    visible_when_all_hidden = visible_row_ids(["a1", "a2"], all_hidden_ctx)
    check("fully hidden range has zero visible rows -> pinsToBottom=false",
          visible_when_all_hidden == [] and not bool(visible_when_all_hidden))
    print("PASS hidden-first-row anchor: stale extents dropped, visible-row override, no converge jump")

    # ---- 9) build 126：纯过程助手行（空正文/无图/非流式/无 footer）hidden，不再吃 flowGap ----
    check("contentless assistant row (empty text, no image, not streaming, no footer) hidden",
          is_contentless_assistant_row("", 0, False, False))
    check("whitespace-only assistant row hidden",
          is_contentless_assistant_row(" \n\t ", 0, False, False))
    check("streaming assistant row kept even with empty text",
          not is_contentless_assistant_row("", 0, False, True))
    check("turn-tail footer assistant row kept even with empty text",
          not is_contentless_assistant_row("", 0, True, False))
    check("assistant row with image (content block or unavailable placeholder) kept",
          not is_contentless_assistant_row("", 1, False, False))
    check("assistant row with text kept", not is_contentless_assistant_row("正文", 0, False, False))
    # 真实会话形状：user, 3 个纯工具步骤 assistant 行（seq 9661/9668/9675）, user
    tool_rows = [{"text": "", "images": 0, "footer": False, "is_streaming": False}
                 for _ in range(3)]
    old_contexts = [None] + [None] * 3 + [None]   # 旧：不在 assistantIDs → officialContext nil → legacy 恒可见
    old_visible = visible_row_ids(["u1", "s0", "s1", "s2", "u2"], old_contexts)
    check("old nil-context path kept 3 pure tool-step rows in ForEach (3 rows = 48pt flowGap)",
          old_visible == ["u1", "s0", "s1", "s2", "u2"] and 3 * FLOW_GAP == 48.0)
    new_contexts = [None] + [
        not is_contentless_assistant_row(m["text"], m["images"], m["footer"], m["is_streaming"])
        for m in tool_rows
    ] + [None]
    all_ids = ["u1", "s0", "s1", "s2", "u2"]
    new_visible = visible_row_ids(all_ids, new_contexts)
    hidden_in_draw = sum(1 for i, rid in enumerate(all_ids)
                         if rid in new_visible and new_contexts[i] is False)
    hidden_gap = hidden_in_draw * FLOW_GAP
    check("build 126: 3 pure process assistant rows are hidden from ForEach and add 0pt gap",
          new_visible == ["u1", "u2"] and hidden_in_draw == 0 and hidden_gap == 0.0)
    check("live streaming assistant row stays visible (running status keeps its anchor)",
          (not is_contentless_assistant_row("", 0, False, True)) is True)
    check("final turn-tail assistant row with footer stays visible",
          (not is_contentless_assistant_row("", 0, True, False)) is True)
    # P1 复核：isSending 时处于末尾的历史纯工具行（sourceSeq 非 nil）不得被误判为流式草稿而豁免隐藏。
    hist_tail_streaming = assistant_row_is_streaming(True, 9661, "h1", "h1", "h1")
    hist_tail_hidden = is_contentless_assistant_row("", 0, False, hist_tail_streaming)
    check("historical pure tool row at tail (isSending, sourceSeq != nil) is NOT streamed -> hidden",
          hist_tail_streaming is False and hist_tail_hidden is True)
    check("historical tail pure tool row is filtered out of visibleRows (running state unaffected)",
          visible_row_ids(["u1", "h1", "u2"], [None, not hist_tail_hidden, None]) == ["u1", "u2"])
    draft_streaming = assistant_row_is_streaming(True, None, "d1", "d1", "d1")
    check("real streaming draft (sourceSeq nil, lastAssistant/lastMessage) stays streamed",
          draft_streaming is True)
    draft_ids = assistant_ids_by_turn([{"id": "d1", "role": "assistant", "text": "正文", "turn": 1}])
    check("streaming draft with non-empty text goes through assistantIDs branch (unaffected)",
          draft_ids == {1: ["d1"]}
          and not is_contentless_assistant_row("正文", 0, False, draft_streaming))
    print("PASS build 126: contentless tool-step assistant rows hidden, 48pt blank gone")

    # ---- 10) 源码不变量（真实 Swift 代码）----
    timeline_src = TIMELINE.read_text(encoding="utf-8")
    snapshot_src = SNAPSHOT.read_text(encoding="utf-8")
    helper_src = HELPER.read_text(encoding="utf-8")
    attachments_src = ATTACHMENTS.read_text(encoding="utf-8")
    mapper_src = MAPPER.read_text(encoding="utf-8")
    check("helper defines all pure functions",
          all(k in helper_src for k in (
              "static func visibleAssistantIDs(", "static func hasVisibleContent(",
              "static func visibleRowIndices(", "static func visibleRowIDs(",
              "static func renderRangeClosingTurn(")))
    check("helper visibleAssistantIDs has footer -> final -> last fallback",
          "if let footerRowID, assistantIDs.contains(footerRowID)" in helper_src
          and "if let finalReplyID, assistantIDs.contains(finalReplyID)" in helper_src
          and "return [last]" in helper_src)
    check("helper renderRangeClosingTurn closes by turn (turns + isUser), not role-only",
          "turns: [Int?]," in helper_src and "isUser: [Bool]" in helper_src
          and "nextTurn != activeTurn" in helper_src and "activeTurn" in helper_src)
    check("helper defines isContentlessAssistantRow (streaming/footer/image keep, trimmed empty hidden)",
          "static func isContentlessAssistantRow(text: String, imageCount: Int," in helper_src
          and "if isStreaming || showsFooter || imageCount > 0 { return false }" in helper_src
          and "text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty" in helper_src)
    check("officialContext calls isContentlessAssistantRow (footer/streaming semantics preserved)",
          "ChatOfficialVisibility.isContentlessAssistantRow(" in timeline_src
          and "text: message.text, imageCount: message.images.count," in timeline_src
          and "showsFooter: message.isTurnTail && message.footer != nil," in timeline_src
          and "isStreaming: store.isSending && message.sourceSeq == nil && message.id == snapshot.lastAssistantID" in timeline_src
          and "snapshot.lastMessageID == message.id) {" in timeline_src)
    check("historyImages uses assistant blockImages only (tool-result images not message images)",
          'let descriptors = item.role == "assistant"' in attachments_src
          and "? item.blockImages + item.unavailableImages" in attachments_src
          and ": item.images + item.unavailableImages" in attachments_src
          and "let descriptors = item.images + item.unavailableImages" not in attachments_src)
    check("RemoteHistoryUIMapper.messageRow uses assistant blockImages only",
          "(isUser ? item.images : item.blockImages) + item.unavailableImages" in mapper_src
          and "let images = (item.images + item.unavailableImages)" not in mapper_src)
    check("officialContext passes footerRowID from snapshot",
          "footerRowID: snapshot.footerRowID(forTurn: turn)" in timeline_src
          and "func footerRowID(forTurn turn: Int) -> String?" in snapshot_src)
    check("settings contract restored: hide = collapsed && (!switchOn || folded == .final)",
          "let hideNonFinalReplies = collapsedCompleted && (!switchOn || folded == .final)" in timeline_src)
    check("timelineRowsContent computes visibleRows once via visibleRowIndices (single filter source)",
          "ChatOfficialVisibility.visibleRowIndices(contextsVisible: contextVisibility)" in timeline_src
          and "let visibleRows: [OfficialDrawnRow] = visibleIndices.map" in timeline_src
          and "let visibleRowIDs: [String] = visibleIndices.map" in timeline_src
          and "hasVisibleContent" in helper_src)
    check("hidden rows no longer feed drawnIDs / ForEach",
          "let drawnIDs: [String] = rows.map { $0.id.uuidString }" not in timeline_src
          and "drawnIDs: visibleRowIDs)" in timeline_src
          and "ForEach(visibleRows) { row in" in timeline_src
          and "visibleKey" in timeline_src)
    check("pinsToBottom uses visible rows",
          "pinsToBottom: !visibleRowIDs.isEmpty" in timeline_src)
    check("up-scroll anchor uses first visible row (override into loadOlderPart/anchoredAbove)",
          "anchorID: firstVisibleID" in timeline_src
          and "private func loadOlderPart(start: Int, ids: [String], anchorID: String? = nil)" in timeline_src
          and "timeline.anchoredAbove(anchorID: anchorID ?? ids[start])" in timeline_src)
    check("timelineRows closes the turn using snapshot turns/isUserRow",
          "ChatOfficialVisibility.renderRangeClosingTurn(\n            baseRange, turns: snapshot.turns, isUser: snapshot.isUserRow)"
          in timeline_src)
    check("snapshot precomputes turns/isUserRow/footerRowIDByTurn",
          all(k in snapshot_src for k in (
              "let turns: [Int?]", "let isUserRow: [Bool]", "let footerRowIDByTurn: [Int: String]",
              "turns = all.map(\\.turn)", "isUserRow = all.map { $0.role == .user }",
              "footers[turn] = message.id.uuidString")))
    check("ChatView+Timeline.swift stays within the 1200-line hard limit",
          len(timeline_src.splitlines()) <= 1200)
    check("ChatOfficialVisibility.swift stays small/pure (Foundation only)",
          "import Foundation" in helper_src and "SwiftUI" not in helper_src
          and len(helper_src.splitlines()) <= 200)
    print("PASS source invariants (helper + ChatView+Timeline + snapshot)")

    print(f"ALL OFFICIAL VISIBILITY REPLAY CHECKS PASSED ({checks} checks)")


if __name__ == "__main__":
    main()
