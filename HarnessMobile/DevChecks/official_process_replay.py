#!/usr/bin/env python3
"""官方过程展示规则离线回放（纯规则镜像，不替代 Swift 真机/编译）。

基线：dsh-client-ui-chat process-activity.ts / step-process.ts / TurnProcessNodeView.tsx /
conversation-nodes/README.zh.md、dsh-client-ui-tool tool-call-model.ts、MessageItem RetryNodeView。
"""

import math
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PROCESS_TIMELINE = ROOT / "HarnessMobile" / "RemoteConversationStore+ProcessTimeline.swift"
LIVE_HISTORY_FLOW = ROOT / "HarnessMobile" / "RemoteConversationStore+LiveHistoryFlow.swift"

DONE = {
    "thinking": "已完成分析", "read": "已读取文件", "readImage": "已读取图片",
    "search": "已搜索代码", "write": "已写入文件", "edit": "修改了文件",
    "commands": "执行了命令", "code": "运行了代码", "webSearch": "已搜索网页",
    "webFetch": "已访问网页", "subagents": "已协调子智能体", "plan": "更新了计划",
    "questions": "向用户提出了问题", "tools": "已调用工具", "context": "已注入上下文",
}
RUNNING = {
    "thinking": "正在分析请求", "read": "正在读取文件", "readImage": "正在读取图片",
    "search": "正在搜索代码", "write": "正在写入文件", "edit": "正在编辑文件",
    "commands": "正在运行命令", "code": "正在运行代码", "webSearch": "正在搜索网页",
    "webFetch": "正在访问网页", "subagents": "正在协调子智能体", "plan": "正在更新计划",
    "questions": "等待你的操作", "tools": "正在调用工具", "context": "正在分析请求",
}


def classify(name):
    # 顺序必须与 process-activity.ts 一致：_inspect 后缀先于 subagent_/terminal_ 前缀。
    if name == "read":
        return "read"
    if name == "read_image":
        return "readImage"
    if name in ("grep", "glob") or name.endswith("_inspect"):
        return "search"
    if name == "write":
        return "write"
    if name in ("edit", "apply_patch"):
        return "edit"
    if name in ("bash", "pwsh", "exec_command", "write_stdin") or name.startswith("terminal_"):
        return "commands"
    if name in ("run_code", "cua_run_code"):
        return "code"
    if name == "web_search":
        return "webSearch"
    if name == "web_fetch":
        return "webFetch"
    if name == "subagent" or name.startswith("subagent_"):
        return "subagents"
    if name in ("todo_write", "create_goal", "update_goal", "get_goal"):
        return "plan"
    if name in ("ask_user_question", "request_user_input"):
        return "questions"
    return "tools"


def combine(counts):
    labels = [DONE[k] for k, _ in counts[:3]]
    if not labels:
        return "已完成分析"
    cont = lambda s: s[:1].lower() + s[1:]
    if len(labels) == 1:
        return labels[0]
    if len(labels) == 2:
        second = labels[1][1:] if labels[0].startswith("已") and labels[1].startswith("已") else labels[1]
        return f"{labels[0]}并{cont(second)}"
    title = f"{labels[0]}，{cont(labels[1])}，{cont(labels[2])}"
    return title + "等" if len(counts) > 3 else title


def summarize(members):
    counts, first_seen, seen = {}, [], set()
    context_count = non_context = 0
    running = None
    preparing = False
    running_time = None
    for member in members:
        kind = member["kind"]
        if kind == "context":
            context_count += 1
        elif kind == "tool":
            cid = member["callId"]
            if cid in seen:
                continue
            seen.add(cid)
            non_context += 1
            cat = classify(member["name"])
            if cat not in counts:
                first_seen.append(cat)
            counts[cat] = counts.get(cat, 0) + 1
            phase = member.get("phase", "ok")
            if phase in ("running", "preparing"):
                started = member.get("startedAt", 0)
                if running_time is None or started > running_time:
                    running_time = started
                    running = cat
                    preparing = phase == "preparing"
    if non_context == 0 and context_count:
        ranked = [("context", context_count)]
    else:
        ranked = sorted(counts.items(), key=lambda kv: (-kv[1], first_seen.index(kv[0])))
    return {"counts": ranked, "running": running, "preparing": preparing}


def group_title(summary, closed):
    counts = summary["counts"]
    if closed:
        return combine(counts)
    if summary["preparing"]:
        return "准备调用工具" if summary["running"] in (None, "thinking", "tools") else "准备" + RUNNING[summary["running"]][2:]
    if summary["running"]:
        return RUNNING[summary["running"]]
    if not counts or counts[0][0] == "context":
        return "正在分析请求"
    return combine(counts) + "，正在思考下一步"


def duration_parts(ms):
    total = max(0, int(math.floor(ms / 1000)))
    hours, minutes, seconds = total // 3600, (total // 60) % 60, total % 60
    out = ""
    if hours > 0:
        out += f"{hours}小时"
    if total >= 60:
        out += f"{minutes}分"
    return out + f"{seconds}秒"


def turn_title(kind, start=None, end=None):
    if kind in ("aborted", "interrupted"):
        return "已停止"
    if kind == "error":
        return "处理失败"
    if start is None or end is None:
        return "已完成"
    return "已完成，用时 " + duration_parts(max(1000, end - start))


def retry_view(phase, status, retry, maximum, mode, delay, now, scheduled, in_flight=False, code=None):
    deadline = None if scheduled is None else scheduled + (delay or 0) / 1000
    waiting = phase == "scheduled" and deadline is not None and deadline > now
    retrying = waiting or (phase == "started" and in_flight)
    if retrying or (phase == "started" and in_flight):
        label = "正在重试模型请求"
    elif phase == "cancelled" or status == "cancelled":
        label = "模型请求重试已取消"
    elif phase == "started":
        label = "已重试模型请求"
    elif waiting:
        label = "正在重试模型请求"
    else:
        label = "等待重试模型请求"
    seconds = None if delay is None else (max(1, math.ceil(deadline - now)) if waiting else max(1, math.ceil(delay / 1000)))
    max_text = "∞" if mode == "always" else (str(maximum) if maximum is not None else None)
    title = f"{label}（{retry}/{max_text}）" if max_text else f"{label}（{retry}）"
    icon = "warning" if code == "EMPTY_RESPONSE" else "wifi"
    return {"label": label, "title": title, "suffix": None if seconds is None else f" · {seconds}s",
            "seconds": seconds, "icon": icon, "retrying": retrying}


def migrate(visibility, expansion):
    if visibility == "hidden":
        return (False, "standard")
    if visibility == "compact":
        return (True, "compact")
    return (True, {"collapsed": "standard", "auto": "detailed", "expanded": "verbose"}[expansion])


def order_process_entries(items, steps):
    """镜像 buildOfficialRemoteHistoryFlow（build 126）：未匹配步骤按 seq flush 到所属 item 之前。

    items: [{"seq", "role"?, "kind"?, "text"?}]（与 targetItems 同序，按 (seq,id)）
    steps: [{"seq", "index"?, "kind"?, "callId"?}]（processSteps 原始顺序）
    返回 [("step", kind, seq, index) / ("reply", seq) / ("retry", seq)]。
    """
    steps_by_seq, seqless = {}, []
    for index, step in enumerate(steps):
        if step.get("seq") is not None:
            steps_by_seq.setdefault(step["seq"], []).append((index, step))
        else:
            seqless.append((index, step))
    for bucket in steps_by_seq.values():
        bucket.sort(key=lambda pair: (pair[1].get("index")
                                      if pair[1].get("index") is not None else 10 ** 9, pair[0]))
    used, entries = set(), []

    def step_key(step):
        return (step.get("kind", "tool"), step.get("callId") or "",
                step.get("seq", -1), step.get("index", -1))

    def append_step(step):
        entries.append(("step", step.get("kind", "tool"), step.get("seq"), step.get("index")))

    for _, step in seqless:
        append_step(step)

    sorted_seqs, cursor = sorted(steps_by_seq), [0]

    def flush_before(seq):
        while cursor[0] < len(sorted_seqs):
            step_seq = sorted_seqs[cursor[0]]
            if seq is not None and step_seq >= seq:
                break
            cursor[0] += 1
            for _, step in steps_by_seq[step_seq]:
                key = step_key(step)
                if key not in used:
                    used.add(key)
                    append_step(step)

    for item in items:
        flush_before(item["seq"])
        if item.get("kind") == "retry":
            entries.append(("retry", item["seq"]))
            continue
        if item.get("role") == "user":
            continue
        if item.get("role") != "assistant":
            continue
        raw_steps = [step for _, step in steps_by_seq.get(item["seq"], [])]
        blocks = item.get("blocks") or []
        # build 128：按 item.blocks 内容块顺序交织（think 先出；text→reply；tool-call 按 callId 匹配，
        # ask_user_question / callId 非空但匹配不到 → 跳过不占位；缺 callId 的块才顺序兜底；
        # 未匹配任何 block 的步骤在第一条 text reply 之前补出）。
        consumed = [False] * len(raw_steps)
        reserved = [False] * len(raw_steps)
        block_match = {}

        def emit_step(index):
            consumed[index] = True
            key = step_key(raw_steps[index])
            if key not in used:
                used.add(key)
                append_step(raw_steps[index])

        for index, step in enumerate(raw_steps):
            if step.get("kind") == "think":
                emit_step(index)
        for block_index, block in enumerate(blocks):
            if block.get("type") != "toolCall" or block.get("name") == "ask_user_question":
                continue
            cid = block.get("callId") or ""
            match = None
            if cid:
                for index, step in enumerate(raw_steps):
                    if (not consumed[index] and not reserved[index]
                            and step.get("kind", "tool") != "think"
                            and (step.get("callId") or "") == cid):
                        match = index
                        break
            else:
                for index, step in enumerate(raw_steps):
                    if not consumed[index] and not reserved[index] and step.get("kind", "tool") != "think":
                        match = index
                        break
            if match is not None:
                reserved[match] = True
                block_match[block_index] = match
        unmatched_emitted = [False]

        def emit_unmatched():
            if unmatched_emitted[0]:
                return
            unmatched_emitted[0] = True
            for index in range(len(raw_steps)):
                if not consumed[index] and not reserved[index]:
                    emit_step(index)

        for block_index, block in enumerate(blocks):
            btype = block.get("type")
            if btype == "text":
                if item.get("text") and block.get("text"):
                    emit_unmatched()
                    entries.append(("reply", item["seq"]))
            elif btype == "toolCall":
                matched = block_match.get(block_index)
                if matched is not None and not consumed[matched]:
                    emit_step(matched)
        emit_unmatched()
        for index in range(len(raw_steps)):
            if not consumed[index]:
                emit_step(index)
    flush_before(None)
    return entries


# ---- build 133：冷启动/中途 attach 历史 flow + live 叠加（镜像 RemoteConversationStore+LiveHistoryFlow.swift） ----

def _norm_state(raw):
    if raw is None:
        return None
    value = str(raw).strip().lower()
    if not value:
        return None
    if value in ("running", "started", "scheduled", "in_progress"):
        return "running"
    if value in ("ok", "done", "completed", "success", "succeeded"):
        return "ok"
    if value in ("error", "failed", "failure"):
        return "error"
    if value in ("stopped", "aborted", "interrupted", "forked", "cancelled", "canceled"):
        return "stopped"
    return "max-tokens" if value == "max-tokens" else value


def merge_activity_step(history, live):
    """镜像 officialMergedActivityStep：已完成的步骤不被 live 的 running 摘要降回 running。"""
    merged = dict(history)
    history_state = _norm_state(history.get("state"))
    live_state = _norm_state(live.get("state"))
    if live_state is not None:
        if live_state == "running" and history_state is not None and history_state != "running":
            effective = history.get("state")
        else:
            effective = live.get("state")
    else:
        effective = history.get("state")
    merged["state"] = effective
    merged["live"] = _norm_state(effective) == "running"
    if live.get("name") and (not history.get("name") or history_state == "running"):
        merged["name"] = live["name"]
    if live.get("callId"):
        merged["callId"] = live["callId"]
    for key in ("seq", "resultSeq", "index"):
        if merged.get(key) is None and live.get(key) is not None:
            merged[key] = live[key]
    if not merged.get("detailAvailable"):
        merged["detailAvailable"] = bool(live.get("detailAvailable"))
    if not merged.get("canLoadDetail"):
        merged["canLoadDetail"] = bool(live.get("canLoadDetail"))
    if live.get("argsRaw") and len(live["argsRaw"]) >= len(history.get("argsRaw") or ""):
        merged["argsRaw"] = live["argsRaw"]
    if live.get("output") and len(live["output"]) >= len(history.get("output") or ""):
        merged["output"] = live["output"]
    if live.get("errorText") and len(live["errorText"]) >= len(history.get("errorText") or ""):
        merged["errorText"] = live["errorText"]
    if live.get("reasoningText") and len(live["reasoningText"]) >= len(history.get("reasoningText") or ""):
        merged["reasoningText"] = live["reasoningText"]
    if (history_state == "running" or not history.get("summary")) and live.get("summary"):
        merged["summary"] = live["summary"]
    if not history.get("diffs") and live.get("diffs"):
        merged["diffs"] = live["diffs"]
    if live.get("truncated"):
        merged["truncated"] = True
    return merged


def match_live_entry(live, history, used_think):
    kind = live.get("kind")
    if kind == "reply":
        for index, entry in enumerate(history):
            if entry.get("kind") == "reply" and entry.get("messageID") == live.get("messageID"):
                return index
        return None
    if kind == "tool":
        call_id = live.get("callId") or ""
        if call_id:
            for index, entry in enumerate(history):
                if entry.get("kind") == "tool" and entry.get("callId") == call_id:
                    return index
        for index, entry in enumerate(history):
            if entry.get("kind") == "tool" and entry.get("id") == live.get("id"):
                return index
        if live.get("seq") is not None and live.get("index") is not None:
            for index, entry in enumerate(history):
                if (entry.get("kind") == "tool" and entry.get("seq") == live.get("seq")
                        and entry.get("index") == live.get("index")):
                    return index
        return None
    if kind == "reasoning":
        live_running = _norm_state(live.get("state")) == "running"
        for index, entry in enumerate(history):
            if entry.get("kind") == "reasoning" and entry.get("id") == live.get("id"):
                # build 135：live running 只认同为 running/live 的历史思考；历史 think 缺 seq 时 id 命名空间
                # think:<turn>:<index> 会与 live 流式 think 撞，不能把当前流式思考吞并进已完成的旧思考。
                if live_running and not (entry.get("live")
                                         or _norm_state(entry.get("state")) == "running"):
                    continue
                return index
        if live.get("seq") is not None and live.get("index") is not None:
            for index, entry in enumerate(history):
                if index in used_think:
                    continue
                if (entry.get("kind") == "reasoning" and entry.get("seq") == live.get("seq")
                        and entry.get("index") == live.get("index")):
                    return index
        summary = (live.get("summary") or "").strip()
        # running 的 live 思考是当前流式块：历史同摘要思考都已落定，不能把当前块吞并进旧思考。
        if summary and not live_running:
            for index, entry in enumerate(history):
                if index in used_think:
                    continue
                if entry.get("kind") == "reasoning" and (entry.get("summary") or "").strip() == summary:
                    return index
        return None
    if kind == "retry":
        for index, entry in enumerate(history):
            if entry.get("kind") == "retry" and entry.get("retryId") == live.get("retryId"):
                return index
        return None
    if kind == "notice":
        for index, entry in enumerate(history):
            if entry.get("kind") == "notice" and entry.get("id") == live.get("id"):
                return index
        for index, entry in enumerate(history):
            if (entry.get("kind") == "notice" and entry.get("noticeKind") == live.get("noticeKind")
                    and entry.get("code") == live.get("code") and entry.get("title") == live.get("title")):
                return index
        return None
    if kind == "context":
        for index, entry in enumerate(history):
            if entry.get("kind") == "context" and entry.get("id") == live.get("id"):
                return index
        return None
    return None


def merge_matched_entry(history, live):
    kind = history.get("kind")
    if kind in ("tool", "reasoning") and live.get("kind") == kind:
        return merge_activity_step(history, live)
    if kind == "retry" and live.get("kind") == "retry":
        merged = dict(history)
        for key in ("retry", "step", "maxRetries", "mode", "delayMs", "phase",
                    "failureCode", "failureMessage", "scheduledAt", "updatedAt", "inFlight"):
            if live.get(key) is not None:
                merged[key] = live[key]
        if live.get("confirmedFailed") is not None:
            merged["confirmedFailed"] = live["confirmedFailed"]
        return merged
    return dict(history)


def merge_live_history_entries(history, live):
    """镜像 officialMergeLiveHistoryEntries：历史作底 + live 叠加，live-only 插到后一个锚点前/末尾。"""
    if not history:
        return [dict(entry) for entry in live]
    if not live:
        return [dict(entry) for entry in history]
    merged = [dict(entry) for entry in history]
    matches, used_think = {}, set()
    for live_index, live_entry in enumerate(live):
        history_index = match_live_entry(live_entry, history, used_think)
        if history_index is None:
            continue
        matches[live_index] = history_index
        if live_entry.get("kind") == "reasoning":
            used_think.add(history_index)
        merged[history_index] = merge_matched_entry(merged[history_index], live_entry)
    insertions = {}
    previous_anchor = None
    for live_index, live_entry in enumerate(live):
        if live_index in matches:
            previous_anchor = matches[live_index]
            continue
        slot = len(history)
        inverted = False
        for nxt in range(live_index + 1, len(live)):
            if nxt in matches:
                # build 135：锚点历史下标须单调递增；下一锚点早于上一锚点（历史/live 顺序不一致）时
                # 保守追加末尾，不把新条目插到前一个锚点之前。
                if previous_anchor is not None and matches[nxt] < previous_anchor:
                    inverted = True
                slot = matches[nxt]
                break
        if inverted:
            slot = len(history)
        insertions.setdefault(slot, []).append(dict(live_entry))
    result = []
    for index in range(len(history)):
        result.extend(insertions.get(index, []))
        result.append(merged[index])
    result.extend(insertions.get(len(history), []))
    return result


def _tool_phase(raw):
    """镜像 OfficialToolPresentation.phase（工具步骤阶段归一）。"""
    value = "" if raw is None else str(raw).strip().lower()
    if value in ("preparing", "pending", "queued"):
        return "preparing"
    if value in ("running", "started", "in_progress", "inprogress", "live"):
        return "running"
    if value in ("ok", "done", "success", "completed", "succeeded"):
        return "ok"
    if value in ("error", "failed", "failure"):
        return "error"
    if value in ("stopped", "aborted", "interrupted", "cancelled", "canceled", "max-tokens"):
        return "stopped"
    return "unknown"


def close_merged_terminal_entries(entries):
    """镜像 officialCloseMergedTerminalEntries（build 135）：合并 flow 已闭合时收口残留 running/未知步骤。

    对齐 officialLiveClose / 历史收口口径：工具 running/preparing/未知 → stopped；思考 running/未知 → ok；
    retry scheduled → cancelled 且清 inFlight；live 旗标一律清掉（重复执行幂等）。
    """
    out = []
    for entry in entries:
        updated = dict(entry)
        kind = entry.get("kind")
        if kind == "tool":
            if _tool_phase(entry.get("state")) in ("running", "preparing", "unknown"):
                updated["state"] = "stopped"
            updated["live"] = False
        elif kind == "reasoning":
            state = _norm_state(entry.get("state"))
            if state is None or state == "running":
                updated["state"] = "ok"
            updated["live"] = False
        elif kind == "retry":
            updated["inFlight"] = False
            if entry.get("phase") == "scheduled":
                updated["phase"] = "cancelled"
        out.append(updated)
    return out


def normalize_merged_final_replies(entries, history_entries):
    """镜像 officialNormalizeMergedFinalReplies（build 135）：合并结果 isFinal 归一到最后一条 reply。

    历史 flow 只给「最后一条无 tool-call 回复」标 isFinal（同 messageID 多块全标），live reply 恒 false。
    最后一条 reply 来自历史（messageID 在历史 reply 里）时保留历史口径（带 tool-call 的中间回复不强行提升）；
    只来自 live 时把该 messageID 的全部 reply 块标 final、其余清掉。
    """
    history_reply_ids = {entry.get("messageID") for entry in history_entries
                         if entry.get("kind") == "reply"}
    last_reply_id = None
    for entry in reversed(entries):
        if entry.get("kind") == "reply":
            last_reply_id = entry.get("messageID")
            break
    if last_reply_id is None or last_reply_id in history_reply_ids:
        return [dict(entry) for entry in entries]
    out = []
    for entry in entries:
        updated = dict(entry)
        if entry.get("kind") == "reply":
            updated["isFinal"] = entry.get("messageID") == last_reply_id
        out.append(updated)
    return out


def merge_live_history_flow(history, live, closed):
    """镜像 officialMergedLiveHistoryFlow 的条目管线（build 135）：合并 → 闭合收口 → isFinal 归一。"""
    entries = merge_live_history_entries(history, live)
    if closed:
        entries = close_merged_terminal_entries(entries)
    return normalize_merged_final_replies(entries, history)


# ---- build 127：官方 presentation-policy / step-process / ReasoningRow 纯逻辑镜像 ----

def policy(mode):
    """镜像 OfficialWorkStepsMode.policy(collapseTiming:foldedReplies:) 的 POLICIES 矩阵。"""
    table = {
        "compact": (True, "collapsed", False, False, False),
        "standard": (True, "collapsed", True, True, False),
        "detailed": (True, "history", True, True, False),
        "verbose": (False, "none", False, True, True),
    }
    fold, grouping, live, reasoning, calls = table[mode]
    return {"foldCompletedTurns": fold, "stepGrouping": grouping,
            "liveProcessDetail": live, "settledReasoningPreview": reasoning,
            "programCallsOpen": calls}


def step_runs_grouped(grouping, turn_open, defer_collapse):
    """镜像官方 step-process.ts stepRunsGrouped。"""
    return grouping == "collapsed" or (grouping == "history" and not turn_open and not defer_collapse)


def step_defer_collapse(collapse_timing, latest_turn, turn, pending_transcript_echo):
    """镜像 ChatTimelineSupport.stepDeferCollapse：next-input + 最新轮 + 无待回声 transcript 输入。"""
    return collapse_timing == "next-input" and latest_turn == turn and not pending_transcript_echo


def live_process_title(label, detail, closed, live_detail):
    """镜像 ChatGroupSeat / OfficialProcessGroupView.headerTitle（' · ' 分隔，空 detail/关闭不加）。"""
    if closed or not live_detail or detail == "":
        return label
    return label + " · " + detail


PARAGRAPH_SEPARATOR = re.compile(r"\r?\n(?:[\t ]*\r?\n)+")


def normalize_newlines(text):
    """镜像 Swift normalizeNewlines：只把 CRLF 规范成 LF（孤立 '\\r' 不动，等价 JS \\r?\\n 口径）。"""
    return text.replace("\r\n", "\n")


def first_line(text):
    normalized = normalize_newlines(text)
    newline = normalized.find("\n")
    return normalized if newline == -1 else normalized[:newline]


def latest_completed_paragraph_first_line(text):
    """镜像官方 ReasoningRow.latestCompletedParagraphFirstLine（先按 normalizeNewlines 规范 CRLF）。"""
    normalized = normalize_newlines(text)
    summary = ""
    paragraph_start = 0
    while True:
        match = PARAGRAPH_SEPARATOR.search(normalized, paragraph_start)
        if match is None:
            paragraph_end = len(normalized)
        else:
            paragraph_end = match.start() + match.group(0).index("\n")
        newline = normalized.find("\n", paragraph_start)
        if newline != -1 and newline <= paragraph_end:
            candidate = normalized[paragraph_start:newline].strip()
            if candidate != "":
                summary = candidate
        if match is None:
            return summary
        paragraph_start = match.start() + len(match.group(0))


def reasoning_summary(text, running):
    summary_text = latest_completed_paragraph_first_line(text) if running else first_line(text)
    return summary_text.replace("**", "")


def reasoning_preview(summary, expanded, running, settled_preview):
    if not expanded and summary != "" and (running or settled_preview):
        return summary
    return None


def check(name, cond):
    if not cond:
        raise AssertionError(name)
    print("PASS", name)


def main():
    check("classify _inspect before subagent/terminal prefix", classify("subagent_inspect") == "search"
          and classify("terminal_inspect") == "search" and classify("terminal_open") == "commands")
    check("classify exact namespaced mismatch -> tools", classify("functions.read") == "tools"
          and classify("Read") == "tools" and classify("browser_inspect") == "search")
    check("all done/running labels official zh",
          DONE["read"] == "已读取文件" and DONE["edit"] == "修改了文件" and RUNNING["tools"] == "正在调用工具")
    check("two categories share 已 and 并", combine([("read", 2), ("search", 1)]) == "已读取文件并搜索代码")
    check("one category no count", combine([("commands", 9)]) == "执行了命令")
    check("three categories comma + more 等", combine([("read", 3), ("commands", 2), ("edit", 2), ("tools", 1)])
          == "已读取文件，执行了命令，修改了文件等")
    check("zero categories closed", combine([]) == "已完成分析")
    check("all context only shows 已注入上下文", group_title(summarize(
        [{"kind": "context"} for _ in range(3)]), True) == "已注入上下文")
    mixed = summarize([{"kind": "context"}, {"kind": "tool", "callId": "a", "name": "read"},
                       {"kind": "tool", "callId": "b", "name": "read"}])
    check("context beside tool excluded from counts", mixed["counts"] == [("read", 2)])
    dedup = summarize([{"kind": "tool", "callId": "x", "name": "grep"},
                       {"kind": "tool", "callId": "x", "name": "read"}])
    check("duplicate callId counts once (first category)", dedup["counts"] == [("search", 1)])
    check("failed/stopped tools still count", summarize(
        [{"kind": "tool", "callId": "a", "name": "bash", "phase": "error"},
         {"kind": "tool", "callId": "b", "name": "read", "phase": "stopped"}])["counts"]
          == [("commands", 1), ("read", 1)])
    run = summarize([{"kind": "tool", "callId": "old", "name": "read", "startedAt": 20, "phase": "running"},
                     {"kind": "tool", "callId": "new", "name": "bash", "startedAt": 10, "phase": "running"}])
    check("running category by latest start time, not last output", run["running"] == "read")
    check("preparing label", group_title({"counts": [], "running": "read", "preparing": True}, False) == "准备读取文件")
    check("running thinking next", group_title(summarize(
        [{"kind": "tool", "callId": "a", "name": "read"}]), False) == "已读取文件，正在思考下一步")
    check("thinking starts analysis", group_title({"counts": [], "running": None, "preparing": False}, False)
          == "正在分析请求")
    check("duration min 1s", duration_parts(0) == "0秒" and duration_parts(37000) == "37秒"
          and duration_parts(61000) == "1分1秒" and duration_parts(3661000) == "1小时1分1秒")
    check("turn terminal labels", turn_title("completed", 0, 37000) == "已完成，用时 37秒"
          and turn_title("aborted", 0, 1000) == "已停止" and turn_title("error", 0, 1000) == "处理失败"
          and turn_title("forked", 0, 1000) == "已完成，用时 1秒")
    check("retry started settled uses scheduled delay seconds",
          retry_view("started", "started", 1, 5, None, 1000, now=10000, scheduled=None)["title"]
          == "已重试模型请求（1/5）" and retry_view("started", "started", 1, 5, None, 1000, now=10000,
                                                   scheduled=None)["suffix"] == " · 1s")
    active = retry_view("scheduled", "scheduled", 2, 5, None, 5000, now=100, scheduled=100)
    check("retry waiting countdown and active label", active["label"] == "正在重试模型请求"
          and active["seconds"] == 5 and active["retrying"])
    unknown_max = retry_view("started", "started", 1, None, None, 1000, now=10, scheduled=None)
    check("null max without mode always not shown as infinity", unknown_max["title"] == "已重试模型请求（1）")
    always = retry_view("started", "started", 1, None, "always", 1000, now=10, scheduled=None)
    check("mode always explicit infinity", always["title"] == "已重试模型请求（1/∞）")
    check("EMPTY_RESPONSE warning icon", retry_view("started", "started", 1, 5, None, 1, 1, None,
                                                    code="EMPTY_RESPONSE")["icon"] == "warning")
    check("in-flight started stays retrying", retry_view("started", "started", 2, 5, None, 5000, 100,
                                                         100, in_flight=True)["label"] == "正在重试模型请求")
    for vis, exp, expected in [("hidden", "collapsed", (False, "standard")),
                               ("compact", "collapsed", (True, "compact")),
                               ("full", "collapsed", (True, "standard")),
                               ("full", "auto", (True, "detailed")),
                               ("full", "expanded", (True, "verbose"))]:
        check(f"migrate {vis}+{exp}", migrate(vis, exp) == expected)
    folded_titles = {"all": "全部回复", "final": "仅最终回答"}
    check("folded reply options use official zh labels",
          folded_titles["final"] == "仅最终回答" and folded_titles["all"] == "全部回复")

    # ---- build 126：步骤按 seq 插到所属回复之前，thin 快照下最终回复之后不再残留过程组 ----
    full_items = [{"seq": 10, "role": "user"},
                  {"seq": 11, "role": "assistant", "text": "r1",
                   "blocks": [{"type": "toolCall"}, {"type": "text", "text": "r1"}]},
                  {"seq": 12, "role": "assistant", "text": "r2",
                   "blocks": [{"type": "toolCall"}, {"type": "text", "text": "r2"}]}]
    full_steps = [{"seq": 11, "index": 0, "kind": "tool"},
                  {"seq": 12, "index": 0, "kind": "tool"}]
    check("full history: seq-matched steps stay before their own reply (existing order unchanged)",
          order_process_entries(full_items, full_steps) == [
              ("step", "tool", 11, 0), ("reply", 11),
              ("step", "tool", 12, 0), ("reply", 12)])

    thin_items = [{"seq": 653, "role": "user"},
                  {"seq": 662, "role": "assistant", "text": "final-1",
                   "blocks": [{"type": "toolCall"}, {"type": "text", "text": "final-1"}]},
                  {"seq": 675, "role": "assistant", "text": "final-2",
                   "blocks": [{"type": "text", "text": "final-2"}]}]
    thin_steps = [{"seq": seq, "index": i, "kind": "tool"}
                  for i, seq in enumerate([605, 610, 655, 662, 668])]
    thin_entries = order_process_entries(thin_items, thin_steps)
    reply_662, reply_675 = thin_entries.index(("reply", 662)), thin_entries.index(("reply", 675))
    before_662 = {entry[2] for entry in thin_entries[:reply_662] if entry[0] == "step"}
    between_662_675 = {entry[2] for entry in thin_entries[reply_662 + 1:reply_675] if entry[0] == "step"}
    check("thin snapshot: steps 605/610/655 land before reply 662 (not after the last reply)",
          before_662 == {605, 610, 655, 662} and 668 not in before_662)
    check("thin snapshot: step 668 lands before reply 675; nothing follows the final reply",
          between_662_675 == {668} and thin_entries[-1] == ("reply", 675))
    # 旧实现：未匹配 item.seq 的步骤全部 append 到结尾（位于最终回复之后 → suffix 过程组残留）。
    legacy_tail = [605, 610, 655, 668]
    legacy_entries = [("step", "tool", 662, 3), ("reply", 662), ("reply", 675)] + [
        ("step", "tool", seq, i) for i, seq in enumerate([605, 610, 655, 668])]
    check("old append-to-tail behaviour reproduces process group after final reply",
          legacy_entries[-1][0] == "step" and {e[2] for e in legacy_entries[3:]} == set(legacy_tail))

    same_seq_steps = [{"seq": 20, "index": 1, "kind": "tool", "callId": "b"},
                      {"seq": 20, "index": 0, "kind": "tool", "callId": "a"}]
    check("same seq keeps stepsBySeq index order (index 0 before index 1) before the reply",
          order_process_entries([{"seq": 20, "role": "assistant", "text": "r",
                                  "blocks": [{"type": "toolCall"}, {"type": "toolCall"},
                                             {"type": "text", "text": "r"}]}], same_seq_steps) == [
              ("step", "tool", 20, 0), ("step", "tool", 20, 1), ("reply", 20)])

    trailing_steps = [{"seq": 42, "index": 0, "kind": "tool"},
                      {"seq": 35, "index": 0, "kind": "tool"}]
    check("steps after the last item flush at tail in ascending seq order",
          order_process_entries([{"seq": 30, "role": "assistant", "text": "r",
                                  "blocks": [{"type": "text", "text": "r"}]}], trailing_steps) == [
              ("reply", 30), ("step", "tool", 35, 0), ("step", "tool", 42, 0)])

    check("seqless steps still prepend (existing behaviour preserved)",
          order_process_entries(
              [{"seq": 1, "role": "assistant", "text": "r",
                "blocks": [{"type": "toolCall"}, {"type": "text", "text": "r"}]}],
              [{"seq": None, "index": 0, "kind": "think"},
               {"seq": 1, "index": 0, "kind": "tool"}]) == [
              ("step", "think", None, 0), ("step", "tool", 1, 0), ("reply", 1)])
    check("mirror dedupe matches Swift raw.callId ?? \"\" (explicit None equals empty)",
          order_process_entries(
              [{"seq": 30, "role": "assistant", "text": "r",
                "blocks": [{"type": "toolCall"}, {"type": "text", "text": "r"}]}],
              [{"seq": 30, "index": 0, "kind": "tool", "callId": None},
               {"seq": 30, "index": 0, "kind": "tool", "callId": ""}]) == [
              ("step", "tool", 30, 0), ("reply", 30)])

    retry_items = [{"seq": 50, "role": "user"},
                   {"seq": 60, "kind": "retry"},
                   {"seq": 70, "role": "assistant", "text": "r",
                    "blocks": [{"type": "text", "text": "r"}]}]
    check("flush runs before retry/user continue branches (steps land before the next item)",
          order_process_entries(retry_items, [{"seq": 65, "index": 0, "kind": "tool"},
                                              {"seq": 55, "index": 0, "kind": "tool"}]) == [
              ("step", "tool", 55, 0), ("retry", 60), ("step", "tool", 65, 0), ("reply", 70)])

    process_src = PROCESS_TIMELINE.read_text(encoding="utf-8")
    check("source: sorted seq flush helper replaces append-to-tail fallback",
          "let sortedStepSeqs = stepsBySeq.keys.sorted()" in process_src
          and "func flushProcessSteps(before seq: Int?)" in process_src
          and "for raw in processSteps {" not in process_src
          and "guard raw.seq != nil else { continue }" not in process_src)
    flush_call = process_src.index("flushProcessSteps(before: item.seq)")
    main_loop = process_src.rfind("for item in targetItems {", 0, flush_call)
    check("source: flush runs at top of targetItems loop (before retry/notice/user continues)",
          main_loop != -1
          and process_src[main_loop + len("for item in targetItems {"):flush_call].strip() == ""
          and flush_call < process_src.index("let seqSteps = stepsBySeq[item.seq]")
          and flush_call < process_src.index('if item.kind == "retry"')
          and flush_call < process_src.index('if item.role == "user"'))
    check("source: remaining steps flushed after loop, seq-matched consumption kept",
          "flushProcessSteps(before: nil)" in process_src
          and "func appendStepIfUnused(_ raw: RemoteTurnStep)" in process_src
          and flush_call < process_src.index("flushProcessSteps(before: nil)")
          < process_src.index("if let final = replyMeta.last"))
    # ---- build 128：同一 assistant/message 的步骤与回复按 item.blocks 内容块顺序交织 ----
    check("source: history interleaves seqSteps with reply by item.blocks order",
          "let steps: [RemoteTurnStep] = seqSteps.map { $0.step }" in process_src
          and 'for (index, raw) in steps.enumerated() where raw.kind == "think"' in process_src
          and "var blockMatch: [Int: Int] = [:]" in process_src
          and "guard case .toolCall(let call) = block, call.name != \"ask_user_question\" else { continue }" in process_src
          and "for index in steps.indices where !consumed[index] && !reserved[index]" in process_src
          and "if steps[index].kind != \"think\", steps[index].callId == call.callId" in process_src
          and "appendStepIfUnused(steps[match])" in process_src
          and "for (index, raw) in steps.enumerated() where !consumed[index] && !reserved[index]" in process_src
          and "if !unmatchedEmitted {" in process_src
          and "if case .text(let text) = block, hasText, !text.isEmpty" in process_src
          and "for (index, raw) in steps.enumerated() where !consumed[index]" in process_src
          and "seqSteps.enumerated()" not in process_src
          and "过程先、正文后的稳定近似" not in process_src)
    block_text_then_tool = [{
        "seq": 1605, "role": "assistant", "text": "看到了，这个退回明显",
        "blocks": [{"type": "text", "text": "看到了，这个退回明显"},
                   {"type": "toolCall", "callId": "send-1"}],
    }]
    block_steps = [{"seq": 1605, "index": 0, "kind": "think", "callId": None},
                   {"seq": 1605, "index": 1, "kind": "tool", "callId": "send-1"}]
    check("history: text before tool-call block → reply before tool group (official seq 1605 order)",
          order_process_entries(block_text_then_tool, block_steps) == [
              ("step", "think", 1605, 0), ("reply", 1605), ("step", "tool", 1605, 1)])
    check("history: tool-call before text block → tool group before reply (block order preserved)",
          order_process_entries([{
              "seq": 7, "role": "assistant", "text": "done",
              "blocks": [{"type": "toolCall", "callId": "a"}, {"type": "text", "text": "done"}],
          }], [{"seq": 7, "index": 0, "kind": "tool", "callId": "a"}]) == [
              ("step", "tool", 7, 0), ("reply", 7)])
    check("history: tool block matches seqStep by callId even when index order differs",
          order_process_entries([{
              "seq": 9, "role": "assistant", "text": "r",
              "blocks": [{"type": "text", "text": "r"},
                         {"type": "toolCall", "callId": "second"},
                         {"type": "toolCall", "callId": "first"}],
          }], [{"seq": 9, "index": 0, "kind": "tool", "callId": "first"},
               {"seq": 9, "index": 1, "kind": "tool", "callId": "second"}]) == [
              ("reply", 9), ("step", "tool", 9, 1), ("step", "tool", 9, 0)])
    check("history: unmatched seqSteps emit before the first text reply; matched tool-call stays at its block position",
          order_process_entries([{
              "seq": 11, "role": "assistant", "text": "r",
              "blocks": [{"type": "text", "text": "r"},
                         {"type": "toolCall", "callId": "matched"}],
          }], [{"seq": 11, "index": 0, "kind": "tool", "callId": "matched"},
               {"seq": 11, "index": 1, "kind": "tool", "callId": "orphan"}]) == [
              ("step", "tool", 11, 1), ("reply", 11), ("step", "tool", 11, 0)])
    check("thin stripped blocks: seq-matched steps still emit before the reply, nothing after",
          order_process_entries([{
              "seq": 662, "role": "assistant", "text": "final-1",
              "blocks": [{"type": "text", "text": "final-1"}],
          }], [{"seq": 662, "index": 0, "kind": "think"},
               {"seq": 662, "index": 1, "kind": "tool", "callId": "tool-1"}]) == [
              ("step", "think", 662, 0), ("step", "tool", 662, 1), ("reply", 662)])
    check("ask_user_question block never steals the next real tool step",
          order_process_entries([{
              "seq": 40, "role": "assistant", "text": "请回答",
              "blocks": [{"type": "text", "text": "请回答"},
                         {"type": "toolCall", "name": "ask_user_question", "callId": "ask-1"},
                         {"type": "toolCall", "name": "read", "callId": "read-1"}],
          }], [{"seq": 40, "index": 0, "kind": "tool", "callId": "read-1"}]) == [
              ("reply", 40), ("step", "tool", 40, 0)])
    check("non-empty callId with no matching block skips (no sequential fallback stealing)",
          order_process_entries([{
              "seq": 41, "role": "assistant", "text": "r",
              "blocks": [{"type": "toolCall", "callId": "ghost"},
                         {"type": "toolCall", "callId": "real"},
                         {"type": "text", "text": "r"}],
          }], [{"seq": 41, "index": 0, "kind": "tool", "callId": "real"}]) == [
              ("step", "tool", 41, 0), ("reply", 41)])

    # ---- build 127：四档策略完全对齐官方 presentation-policy / step-process / ReasoningRow ----
    official_policies = {
        "compact": {"foldCompletedTurns": True, "stepGrouping": "collapsed",
                    "liveProcessDetail": False, "settledReasoningPreview": False,
                    "programCallsOpen": False},
        "standard": {"foldCompletedTurns": True, "stepGrouping": "collapsed",
                     "liveProcessDetail": True, "settledReasoningPreview": True,
                     "programCallsOpen": False},
        "detailed": {"foldCompletedTurns": True, "stepGrouping": "history",
                     "liveProcessDetail": True, "settledReasoningPreview": True,
                     "programCallsOpen": False},
        "verbose": {"foldCompletedTurns": False, "stepGrouping": "none",
                    "liveProcessDetail": False, "settledReasoningPreview": True,
                    "programCallsOpen": True},
    }
    check("build 127 policy matrix matches official presentation-policy.ts for all four modes",
          all(policy(m) == official_policies[m] for m in ("compact", "standard", "detailed", "verbose")))
    check("compact vs standard differ (liveProcessDetail + settledReasoningPreview; previously identical)",
          policy("compact") != policy("standard")
          and policy("standard")["liveProcessDetail"] and policy("standard")["settledReasoningPreview"]
          and not policy("compact")["liveProcessDetail"]
          and not policy("compact")["settledReasoningPreview"])
    check("verbose folds nothing, groups nothing, previews settled reasoning, opens program calls",
          policy("verbose") == official_policies["verbose"])
    check("programCallsOpen is true only for verbose (mobile has no subCalls data -> N/A, never faked)",
          [m for m in official_policies if policy(m)["programCallsOpen"]] == ["verbose"])

    check("stepRunsGrouped: collapsed groups always (open/closed, defer or not)",
          all(step_runs_grouped("collapsed", t, d) for t in (True, False) for d in (True, False)))
    check("stepRunsGrouped: history open turn is flat",
          step_runs_grouped("history", True, True) is False
          and step_runs_grouped("history", True, False) is False)
    check("stepRunsGrouped: history closed groups unless deferred",
          step_runs_grouped("history", False, False) is True
          and step_runs_grouped("history", False, True) is False)
    check("stepRunsGrouped: none never groups",
          all(step_runs_grouped("none", t, d) is False for t in (True, False) for d in (True, False)))
    check("deferCollapse: only next-input + latest turn + no pending transcript echo",
          step_defer_collapse("next-input", 5, 5, False) is True
          and step_defer_collapse("next-input", 5, 5, True) is False
          and step_defer_collapse("next-input", 6, 5, False) is False
          and step_defer_collapse("completion", 5, 5, False) is False)
    detailed_policy = policy("detailed")
    detailed_defer_grouped = step_runs_grouped(
        detailed_policy["stepGrouping"], False,
        step_defer_collapse("next-input", 5, 5, False))
    detailed_next_input_grouped = step_runs_grouped(
        detailed_policy["stepGrouping"], False,
        step_defer_collapse("next-input", 5, 5, True))
    detailed_completion_grouped = step_runs_grouped(
        detailed_policy["stepGrouping"], False,
        step_defer_collapse("completion", 5, 5, False))
    check("detailed + next-input + defer: latest completed turn stays flat (no group headers)",
          detailed_defer_grouped is False)
    check("detailed + next-input: next user input (pending echo) collapses -> grouped",
          detailed_next_input_grouped is True)
    check("detailed + completion: closed historical turns keep group headers",
          detailed_completion_grouped is True)
    check("standard/verbose closed turns: standard grouped, verbose flat",
          step_runs_grouped("collapsed", False, False) is True
          and step_runs_grouped("none", False, False) is False)

    check("liveProcessDetail title: running adds ' · ' + detail when policy allows",
          live_process_title("正在读取文件", "README.md", False, True) == "正在读取文件 · README.md")
    check("liveProcessDetail title: empty detail adds no separator; closed group never adds detail",
          live_process_title("正在读取文件", "", False, True) == "正在读取文件"
          and live_process_title("已读取文件", "README.md", True, True) == "已读取文件")
    check("liveProcessDetail title: compact/verbose policy false never adds detail",
          live_process_title("正在读取文件", "README.md", False, False) == "正在读取文件")

    check("reasoning firstLine: first newline or full text",
          first_line("first\nsecond") == "first" and first_line("only") == "only")
    check("reasoning latestCompletedParagraphFirstLine: latest completed paragraph, trailing no-newline ignored",
          latest_completed_paragraph_first_line("a\nb") == "a"
          and latest_completed_paragraph_first_line("first\nsecond\n\nthird\nmore") == "third"
          and latest_completed_paragraph_first_line("one\n\nlast") == "one"
          and latest_completed_paragraph_first_line("single") == "")
    check("reasoning latestCompletedParagraphFirstLine: whitespace blank lines + CRLF separators",
          latest_completed_paragraph_first_line("a\n \nb") == "a"
          and latest_completed_paragraph_first_line("a\r\n\r\nb\n") == "b"
          and latest_completed_paragraph_first_line("a\n\n\nb\n") == "b")
    check("reasoning summary strips all '**' and selects running vs settled strategy",
          reasoning_summary("**bold** first\nrest", False) == "bold first"
          and reasoning_summary("first\nsecond\n\n**third**\nmore", True) == "third")
    check("reasoning CRLF: firstLine/latestCompleted normalize CRLF to LF (Swift Character fix)",
          first_line("first\r\nsecond") == "first"
          and latest_completed_paragraph_first_line("one\r\n\r\ntwo\r\n") == "two"
          and reasoning_summary("**bold** first\r\nrest", False) == "bold first"
          and reasoning_summary("first\r\nsecond\r\n\r\n**third**\r\nmore", True) == "third")
    check("reasoning CRLF: lone '\\r' is not a newline and stays untouched (matches JS)",
          first_line("first\rsecond") == "first\rsecond"
          and latest_completed_paragraph_first_line("a\rb\nc") == "a\rb")
    check("reasoning running preview renders under CRLF paragraphs (no empty preview)",
          reasoning_preview(reasoning_summary("first\r\n\r\n**tail**\r\n", True),
                            False, True, False) == "tail")
    check("reasoning preview: !expanded && summary != '' && (running || settledReasoningPreview)",
          reasoning_preview("preview", False, False, True) == "preview"
          and reasoning_preview("preview", True, False, True) is None
          and reasoning_preview("", False, False, True) is None
          and reasoning_preview("preview", False, True, False) == "preview"
          and reasoning_preview("preview", False, False, False) is None)

    presentation_src = (ROOT / "HarnessMobile" / "OfficialProcessPresentation.swift").read_text(encoding="utf-8")
    views_src = (ROOT / "HarnessMobile" / "OfficialProcessViews.swift").read_text(encoding="utf-8")
    settings_src = (ROOT / "HarnessMobile" / "AppSettings.swift").read_text(encoding="utf-8")
    detail_src = (ROOT / "HarnessMobile" / "SettingsDetailPages.swift").read_text(encoding="utf-8")
    support_src = (ROOT / "HarnessMobile" / "ChatTimelineSupport.swift").read_text(encoding="utf-8")
    timeline_src = (ROOT / "HarnessMobile" / "ChatView+Timeline.swift").read_text(encoding="utf-8")
    check("source: OfficialPresentationPolicy + stepRunsGrouped mirror official step-process.ts",
          "struct OfficialPresentationPolicy: Equatable {" in presentation_src
          and "func policy(collapseTiming: OfficialCollapseTiming = .completion," in presentation_src
          and "foldedReplies: OfficialFoldedReplies = .all) -> OfficialPresentationPolicy {" in presentation_src
          and "static func stepRunsGrouped(_ grouping: OfficialStepGrouping, turnOpen: Bool, deferCollapse: Bool) -> Bool {" in presentation_src
          and "grouping == .collapsed || (grouping == .history && !turnOpen && !deferCollapse)" in presentation_src)
    check("source: OfficialTurnHeaderPresentation.displayState mirrors TurnProcessNodeView open state",
          "static func displayState(_ state: OfficialTurnHeaderState," in presentation_src
          and "if !policy.foldCompletedTurns {" in presentation_src
          and "guard stepDefer else { return state }" in presentation_src
          and "canCollapse: false, defaultOpen: true," in presentation_src)
    check("source: four-mode policy matrix matches official POLICIES",
          "case .compact: spec = (true, .collapsed, false, false, false)" in presentation_src
          and "case .standard: spec = (true, .collapsed, true, true, false)" in presentation_src
          and "case .detailed: spec = (true, .history, true, true, false)" in presentation_src
          and "case .verbose: spec = (false, .none, false, true, true)" in presentation_src)
    check("source: OfficialCollapseTiming mirrors COLLAPSE_TIMINGS + official zh labels",
          'case nextInput = "next-input"' in presentation_src
          and 'case .completion: return "回答结束后"' in presentation_src
          and 'case .nextInput: return "下次有新消息时"' in presentation_src)
    check("source: OfficialReasoningPreview mirrors ReasoningRow (firstLine/latestCompleted/summary/preview)",
          "static func latestCompletedParagraphFirstLine(_ text: String) -> String {" in presentation_src
          and 'replacingOccurrences(of: "**", with: "")' in presentation_src
          and "guard !expanded, !summary.isEmpty, running || policy.settledReasoningPreview else { return nil }" in presentation_src)
    check("source: reasoning preview normalizes CRLF before Character-based newline scanning",
          'text.replacingOccurrences(of: "\\r\\n", with: "\\n")' in presentation_src
          and "let normalized = normalizeNewlines(text)" in presentation_src
          and "separator(in: normalized, from: searchStart)" in presentation_src
          and 'firstIndex(of: "\\n")' in presentation_src)
    check("source: old showsGroupHeader/showsGroupBodyFlat removed from production code",
          "showsGroupHeader" not in presentation_src and "showsGroupBodyFlat" not in presentation_src
          and "showsGroupHeader" not in views_src and "showsGroupBodyFlat" not in views_src)
    check("source: process group uses stepRunsGrouped (history/detailed defer) and liveProcessDetail title",
          "OfficialPresentationPolicy.stepRunsGrouped(policy.stepGrouping," in views_src
          and "turnOpen: timeline.isOpen," in views_src
          and "deferCollapse: stepDeferCollapse)" in views_src
          and "guard !group.closed, policy.liveProcessDetail else { return label }" in views_src
          and 'return label + " · " + detail' in views_src)
    check("source: group body flat iff !grouped (verbose all; detailed running/deferred)",
          "private var showsHeader: Bool { grouped }" in views_src
          and "private var bodyIsFlat: Bool { !grouped }" in views_src)
    check("source: reasoning row uses official summary/preview and '思考' + ' · ' + preview",
          'OfficialReasoningPreview.summary(text: bodyText ?? "", running: running)' in views_src
          and "OfficialReasoningPreview.preview(summary: summaryText," in views_src
          and 'return OfficialCopy.think + " · " + previewText' in views_src
          and ".lineLimit(1)" in views_src)
    check("source: officialContext resolves policy + stepDefer + displayState",
          "let policy = settings.presentationPolicy(for: backend)" in timeline_src
          and "let stepDefer = snapshot.stepDeferCollapse(for: turn, policy: policy)" in timeline_src
          and "OfficialTurnHeaderPresentation.displayState($0, policy: policy, stepDefer: stepDefer)" in timeline_src
          and "if policy.mode == .verbose { return true }" in timeline_src
          and "stepDeferCollapse: context.stepDeferCollapse" in timeline_src)
    # ---- build 128：分割线只在前一可见行是真实过程/输出行时显示；live interleaved 用户行锚定 running 过程组 ----
    def running_divider(last_role, is_user_anchor, show_prefix, show_header):
        if last_role is None:
            return False
        if last_role != "user":
            return True
        if is_user_anchor:
            return show_prefix or show_header
        return False
    check("build 128: running divider requires a real previous visible process/output row",
          running_divider("assistant", False, False, False) is True
          and running_divider(None, False, False, False) is False
          and running_divider("user", False, False, False) is False
          and running_divider("user", True, False, False) is False
          and running_divider("user", True, True, False) is True
          and running_divider("user", True, False, True) is True
          and "runningShowsDivider" in timeline_src
          and "liveActivityAbove" not in timeline_src
          and "guard let lastVisible else { return false }" in timeline_src
          and "if lastVisible.message.role != .user { return true }" in timeline_src
          and "return ctx.showPrefix || ctx.showHeader" in timeline_src)
    check("build 128: live interleaved user anchors running process after the user bubble",
          "let lastUserIndex = snapshot.messages.lastIndex(where: { $0.role == .user })" in timeline_src
          and "let isInterleavedLiveUser = !assistantIDs.isEmpty && userAfterLastAssistant && timeline.isOpen" in timeline_src
          and "let lastAssistantIndex = assistantIDs.last.flatMap { snapshot.ids.firstIndex(of: $0) }" in timeline_src
          and "let suffixMovedToUser = timeline.isOpen && isLastVisible && liveTailMovedToUser" in timeline_src
          and "let segmentIndex = assistantIDs.isEmpty ? 0 : assistantIDs.count" in timeline_src)
    check("build 128: ChatBottomFollow pins same-frame before async follow (running row stays put)",
          "var pin: ((CGFloat) -> Void)? = nil" in support_src
          and "pin?(new.contentHeight)" in support_src
          and "scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target), animated: false)" in timeline_src
          and "private func pinBottomSynchronously(contentHeight: CGFloat) {" in timeline_src)
    check("source: snapshot derives latestTurn + pending transcript echo only from real store data",
          "let latestTurn: Int?" in support_src and "let hasPendingTranscriptEcho: Bool" in support_src
          and "latestTurn = all.last(where: { $0.turn != nil })?.turn" in support_src
          and "hasPendingTranscriptEcho = all[(latestIndex + 1)...].contains { $0.role == .user }" in support_src
          and "func stepDeferCollapse(for turn: Int, policy: OfficialPresentationPolicy) -> Bool {" in support_src
          and "policy.collapseTiming == .nextInput && latestTurn == turn && !hasPendingTranscriptEcho" in support_src)
    check("source: AppSettings persists collapseTiming (unified + local/remote override) with default completion",
          'static let collapseTimingKey = "harness-mobile.settings.collapse-timing.v1"' in settings_src
          and 'static let localCollapseTimingKey = "harness-mobile.settings.collapse-timing-local.v1"' in settings_src
          and 'static let remoteCollapseTimingKey = "harness-mobile.settings.collapse-timing-remote.v1"' in settings_src
          and ".flatMap { OfficialCollapseTiming(rawValue: $0) } ?? .completion" in settings_src
          and "func collapseTiming(for backend: ActivityDisplayBackend) -> OfficialCollapseTiming {" in settings_src
          and "func setCollapseTiming(_ value: OfficialCollapseTiming, for backend: ActivityDisplayBackend) {" in settings_src
          and "func presentationPolicy(for backend: ActivityDisplayBackend) -> OfficialPresentationPolicy {" in settings_src
          and "workStepsMode(for: backend).policy(collapseTiming: collapseTiming(for: backend)," in settings_src
          and "foldedReplies: foldedReplies(for: backend))" in settings_src)
    check("source: new-install defaults official (detailed / all / completion), stored values preserved",
          "hasLegacyModeKeys" in settings_src
          and ": (show: true, mode: OfficialWorkStepsMode.detailed)" in settings_src
          and ".flatMap { OfficialFoldedReplies(rawValue: $0) } ?? .all" in settings_src
          and "let storedMode = defaults.string(forKey: Self.workStepsModeKey).flatMap { OfficialWorkStepsMode(rawValue: $0) }" in settings_src)
    check("source: settings rows follow official order 显示工作过程 -> 工作步骤展示 -> 收起时机 -> 收起后回复",
          0 < detail_src.index('title: "显示工作过程"')
          < detail_src.index('title: "工作步骤展示"')
          < detail_src.index('title: "工作步骤收起时机"')
          < detail_src.index('title: "收起后显示的回复"'))
    check("source: collapsed-replies row hidden when mode == verbose (official TranscriptViewRow)",
          "if mode.wrappedValue != .verbose {" in detail_src
          and detail_src.index("if mode.wrappedValue != .verbose {")
          < detail_src.index('title: "收起后显示的回复"'))
    check("source: settings copy uses official zh title/description/options",
          'subtitle: "选择希望看到多少工具调用细节 · " + modeDescription(mode.wrappedValue)' in detail_src
          and 'subtitle: "选择何时自动收起工作步骤"' in detail_src
          and '"工作步骤收起后，保留哪些助手回复 · " + foldedDescription(folded.wrappedValue)' in detail_src
          and 'HMSettingControlBlock(title: "工作步骤展示",' in detail_src
          and "options: OfficialCollapseTiming.allCases," in detail_src)
    check("source: performance group renamed 性能与用量 with official description, old title gone",
          'usageGroup(header: "性能与用量"' in detail_src
          and 'usageGroup(header: "性能与用量 · 本机手机"' in detail_src
          and 'usageGroup(header: "性能与用量 · 远程电脑"' in detail_src
          and 'subtitle: "选择性能与用量信息展示的详细程度"' in detail_src
          and "用量与性能" not in detail_src)

    # ---- build 133：冷启动/中途 attach 运行中轮次 = 历史 flow 作底 + live 叠加 ----
    def h_tool(cid, state="ok", **kw):
        return {"kind": "tool", "id": "tool:" + cid, "callId": cid,
                "name": kw.get("name", "bash"), "summary": kw.get("summary", "已运行命令"),
                "state": state, "index": kw.get("index", 0), "seq": kw.get("seq", 10)}

    def h_think(tid, summary, state="ok", **kw):
        return {"kind": "reasoning", "id": tid, "summary": summary, "state": state,
                "seq": kw.get("seq"), "index": kw.get("index", 0),
                "reasoningText": kw.get("reasoningText")}

    def h_reply(rid, message_id, text):
        return {"kind": "reply", "id": rid, "messageID": message_id, "text": text, "isFinal": False}

    # A) 冷启动 attach：历史含子智能体/已完成分析/已完结回复；live 含 live-steps 重复思考 + 当前工具 + 流式回复。
    hist = [
        h_tool("sub-1", name="subagent", summary="已完成子智能体任务"),
        h_think("think:7:11:0", "已完成分析", seq=11, index=0, reasoningText="分析正文"),
        h_reply("m-reply-0", "m-reply", "Kimi 那份复核已返回…"),
    ]
    live = [
        {"kind": "tool", "id": "tool:sub-1", "callId": "sub-1", "state": "ok",
         "summary": "已完成子智能体任务"},
        {"kind": "reasoning", "id": "think:7:0", "seq": None, "index": 0,
         "summary": "已完成分析", "state": "ok"},
        {"kind": "tool", "id": "tool:bash-2", "callId": "bash-2", "name": "bash",
         "summary": "正在运行命令", "state": "running"},
        {"kind": "reply", "id": "draft-1", "messageID": "draft-1", "text": "继续输出", "isFinal": False},
    ]
    merged = merge_live_history_entries(hist, live)
    check("attach merge: history base keeps subagent/think/reply, live-steps think dedupes by summary, new live tool/reply append in order",
          [e["kind"] for e in merged] == ["tool", "reasoning", "reply", "tool", "reply"]
          and [e.get("id") for e in merged[:3]] == ["tool:sub-1", "think:7:11:0", "m-reply-0"]
          and merged[0]["state"] == "ok" and merged[1]["state"] == "ok"
          and merged[3]["callId"] == "bash-2" and merged[3]["state"] == "running"
          and merged[4]["messageID"] == "draft-1")

    # B) 状态：历史已完成不被 live 的 running 摘要降级；历史 running 接受 live 终态。
    hist = [
        h_tool("a", state="ok", summary="已读取文件"),
        h_tool("b", state="running", summary="正在读取文件"),
        h_think("think:7:21:0", "已完成分析", state="running", seq=21, index=0),
        h_think("think:7:22:0", "已完成分析二", state="ok", seq=22, index=0),
        h_tool("c", state="running", summary="正在运行命令"),
    ]
    live = [
        {"kind": "tool", "id": "tool:a", "callId": "a", "state": "running", "summary": "已读取文件"},
        {"kind": "tool", "id": "tool:b", "callId": "b", "state": "ok", "summary": "已读取文件"},
        {"kind": "reasoning", "id": "think:7:0", "seq": None, "index": 0,
         "summary": "已完成分析", "state": "ok"},
        {"kind": "reasoning", "id": "think:7:1", "seq": None, "index": 1,
         "summary": "已完成分析二", "state": "ok"},
        {"kind": "tool", "id": "tool:c", "callId": "c", "state": "error", "summary": "命令失败"},
    ]
    merged = merge_live_history_entries(hist, live)
    check("attach merge state: open-turn history think running adopts live ok; completed step not downgraded to running",
          [e["state"] for e in merged] == ["ok", "ok", "ok", "ok", "error"]
          and [e["live"] for e in merged] == [False, False, False, False, False]
          and len(merged) == 5)
    # B2) 同 id/seq 的 running live 是同一思考的旧帧：历史 ok 不降级；同摘要但无 id/seq 的 running live 是新思考，不吞并。
    hist = [h_think("think:7:41:0", "分析三", state="ok", seq=41, index=0)]
    live = [{"kind": "reasoning", "id": "think:7:41:0", "seq": 41, "index": 0,
             "summary": "分析三", "state": "running"}]
    merged = merge_live_history_entries(hist, live)
    check("attach merge think: same id/seq live running cannot downgrade history ok",
          len(merged) == 1 and merged[0]["state"] == "ok" and merged[0]["live"] is False)
    hist = [h_think("think:7:51:0", "已完成分析", state="ok", seq=51, index=0)]
    live = [{"kind": "reasoning", "id": "think:7:0", "seq": None, "index": 0,
             "summary": "已完成分析", "state": "running"}]
    merged = merge_live_history_entries(hist, live)
    check("attach merge think: running live with same summary as completed history is a new think, not swallowed",
          len(merged) == 2 and merged[0]["id"] == "think:7:51:0" and merged[0]["state"] == "ok"
          and merged[1]["state"] == "running" and merged[1]["id"] == "think:7:0")

    # C) 历史刷新超前：历史 [R1, T2]，live [R1, N, T2] → 新条目 N 插到后一个锚点 T2 之前。
    hist = [h_reply("m1-0", "m1", "第一段"), h_tool("t2", state="running", summary="正在运行命令")]
    live = [
        {"kind": "reply", "id": "m1", "messageID": "m1", "text": "第一段", "isFinal": False},
        {"kind": "reply", "id": "draft-n", "messageID": "draft-n", "text": "实时新增", "isFinal": False},
        {"kind": "tool", "id": "tool:t2", "callId": "t2", "state": "running", "summary": "正在运行命令"},
    ]
    merged = merge_live_history_entries(hist, live)
    check("attach merge order: live-only entry inserts before its next live anchor, not after all history",
          [e["kind"] for e in merged] == ["reply", "reply", "tool"]
          and merged[0]["messageID"] == "m1" and merged[1]["messageID"] == "draft-n"
          and merged[2]["callId"] == "t2")

    # D) 多步历史 think 共享块 index 0：live think 无 seq/index ordinal 只能按摘要配对，不能按 index 撞。
    hist = [
        h_think("think:7:11:0", "分析一", seq=11, index=0),
        h_think("think:7:12:0", "分析二", seq=12, index=0),
    ]
    live = [{"kind": "reasoning", "id": "think:7:0", "seq": None, "index": 0,
             "summary": "分析一", "state": "ok"}]
    merged = merge_live_history_entries(hist, live)
    check("attach merge think: multiple history thinks sharing index 0 stay distinct; live think maps by summary",
          len(merged) == 2 and [e["id"] for e in merged] == ["think:7:11:0", "think:7:12:0"]
          and [e["summary"] for e in merged] == ["分析一", "分析二"])

    # E) 两条同摘要 live think 与两条同摘要 history think 一对一配对，不重复追加。
    hist = [
        h_think("think:7:31:0", "已完成分析", seq=31, index=0),
        h_think("think:7:32:0", "已完成分析", seq=32, index=0),
    ]
    live = [
        {"kind": "reasoning", "id": "think:7:0", "seq": None, "index": 0,
         "summary": "已完成分析", "state": "ok"},
        {"kind": "reasoning", "id": "think:7:1", "seq": None, "index": 1,
         "summary": "已完成分析", "state": "ok"},
    ]
    merged = merge_live_history_entries(hist, live)
    check("attach merge think: same-summary live/history thinks pair one-to-one (no duplicate append)",
          len(merged) == 2 and [e["id"] for e in merged] == ["think:7:31:0", "think:7:32:0"])

    # F) 多块历史 reply（同 messageID）遇到 live 完整 reply：保留历史块序、不追加完整重复。
    hist = [h_reply("m1-0", "m1", "甲"), h_reply("m1-1", "m1", "乙")]
    live = [{"kind": "reply", "id": "m1", "messageID": "m1", "text": "甲乙", "isFinal": False}]
    merged = merge_live_history_entries(hist, live)
    check("attach merge reply: multi-block history replies kept; live duplicate by messageID dropped",
          len(merged) == 2 and [e["text"] for e in merged] == ["甲", "乙"]
          and [e["id"] for e in merged] == ["m1-0", "m1-1"])

    # G) retry 状态 live 最新；空边直接返回另一侧。
    hist = [{"kind": "retry", "retryId": "r1", "phase": "scheduled", "inFlight": False}]
    live = [{"kind": "retry", "retryId": "r1", "phase": "started", "inFlight": True}]
    merged = merge_live_history_entries(hist, live)
    check("attach merge retry: live phase/inFlight latest; empty sides pass through",
          len(merged) == 1 and merged[0]["phase"] == "started" and merged[0]["inFlight"] is True
          and merge_live_history_entries([], live) == live
          and merge_live_history_entries(hist, []) == hist)

    # ---- build 135：冷启动合并边界 P2（think 同 id 守卫 / isFinal 归一 / 终态收口 / 锚点异序） ----
    # H) 历史 think 缺 seq 时 id 命名空间 `think:<turn>:<index>` 与 live 流式 think 撞：live running 不得被已完成历史思考吞并。
    hist = [h_think("think:7:0", "已完成分析", state="ok", seq=None, index=0)]
    live = [{"kind": "reasoning", "id": "think:7:0", "seq": None, "index": 0,
             "summary": "已完成分析", "state": "running", "live": True}]
    merged = merge_live_history_entries(hist, live)
    check("build 135 think guard: running live think with colliding seqless id is appended, not swallowed by completed history think",
          len(merged) == 2 and [e["id"] for e in merged] == ["think:7:0", "think:7:0"]
          and merged[0]["state"] == "ok" and merged[0].get("live") is not True
          and merged[1]["state"] == "running" and merged[1].get("live") is True)
    # 反例：旧实现 id 命中即合并（无 running 守卫）→ 合并结果只有 1 条已完成历史思考，live 流式思考被吞。
    def legacy_match_by_id(live_entry, history_entries):
        for index, entry in enumerate(history_entries):
            if (entry.get("kind") == live_entry.get("kind")
                    and entry.get("id") == live_entry.get("id")):
                return index
        return None

    legacy_index = legacy_match_by_id(live[0], hist)
    legacy_merged = [merge_activity_step(hist[index], live[0]) if index == legacy_index else hist[index]
                     for index in range(len(hist))]
    check("build 135 think guard: old id-first match (no running guard) would swallow live running think into completed history",
          legacy_index == 0 and len(legacy_merged) == 1
          and legacy_merged[0]["state"] == "ok" and legacy_merged[0]["live"] is False)
    # 正常匹配不受影响：同一思考旧帧（历史带 seq、live running）仍按 seq+index 合并，不重复追加、不降级。
    hist = [h_think("think:7:41:0", "分析三", state="ok", seq=41, index=0)]
    live = [{"kind": "reasoning", "id": "think:7:41:0", "seq": 41, "index": 0,
             "summary": "分析三", "state": "running"}]
    merged = merge_live_history_entries(hist, live)
    check("build 135 think guard: same id+seq live running still merges via seq+index (no duplicate, no downgrade)",
          len(merged) == 1 and merged[0]["id"] == "think:7:41:0"
          and merged[0]["state"] == "ok" and merged[0]["live"] is False)
    # 历史 running 同 id 思考仍采纳 live running（同一块）；非 running live 同 id 仍按 id 合并。
    hist = [h_think("think:7:0", "分析中", state="running", seq=None, index=0, reasoningText="分析")]
    live = [{"kind": "reasoning", "id": "think:7:0", "seq": None, "index": 0,
             "summary": "分析中", "state": "running", "live": True}]
    merged = merge_live_history_entries(hist, live)
    check("build 135 think guard: running history think with same id still adopts live running",
          len(merged) == 1 and merged[0]["state"] == "running")
    hist = [h_think("think:7:0", "已完成分析", state="ok", seq=None, index=0)]
    live = [{"kind": "reasoning", "id": "think:7:0", "seq": None, "index": 0,
             "summary": "已完成分析", "state": "ok"}]
    merged = merge_live_history_entries(hist, live)
    check("build 135 think guard: settled live think with same id still matches history by id",
          len(merged) == 1 and merged[0]["state"] == "ok")

    # I) 合并后 isFinal 归一：live 已终态、历史未刷新窗口里历史旗标可能停在旧回复上。
    hist = [
        {"kind": "reply", "id": "m1-0", "messageID": "m1", "text": "旧回复", "isFinal": True},
        {"kind": "tool", "id": "tool:t1", "callId": "t1", "state": "ok", "summary": "已读取文件",
         "seq": 12, "index": 0},
    ]
    live = [
        {"kind": "reply", "id": "m1", "messageID": "m1", "text": "旧回复", "isFinal": False},
        {"kind": "tool", "id": "tool:t1", "callId": "t1", "state": "ok", "summary": "已读取文件",
         "seq": 12, "index": 0},
        {"kind": "reply", "id": "m2", "messageID": "m2", "text": "最终回复", "isFinal": False},
    ]
    merged = merge_live_history_flow(hist, live, closed=True)
    check("build 135 isFinal: merged last live reply becomes the only final; stale history final cleared",
          [(e["messageID"], e["isFinal"]) for e in merged if e["kind"] == "reply"]
          == [("m1", False), ("m2", True)])
    # 多块：最终 messageID 的全部 reply 块一起标 final（与历史构建口径一致）。
    hist = [{"kind": "reply", "id": "m1-0", "messageID": "m1", "text": "甲", "isFinal": True}]
    live = [
        {"kind": "reply", "id": "m1", "messageID": "m1", "text": "甲", "isFinal": False},
        {"kind": "reply", "id": "m2-a", "messageID": "m2", "text": "乙", "isFinal": False},
        {"kind": "reply", "id": "m2-b", "messageID": "m2", "text": "丙", "isFinal": False},
    ]
    merged = merge_live_history_flow(hist, live, closed=True)
    check("build 135 isFinal: every reply block of the final message is flagged, others cleared",
          [(e["id"], e["isFinal"]) for e in merged if e["kind"] == "reply"]
          == [("m1-0", False), ("m2-a", True), ("m2-b", True)])
    # 历史口径保留：最后一条 reply 来自历史且是带 tool-call 的中间回复（历史未标 final）时不强行提升。
    hist = [
        {"kind": "reply", "id": "m1-0", "messageID": "m1", "text": "最终回答", "isFinal": True},
        {"kind": "tool", "id": "tool:t2", "callId": "t2", "state": "ok", "summary": "已读取文件",
         "seq": 22, "index": 0},
        {"kind": "reply", "id": "m2-0", "messageID": "m2", "text": "中间回复", "isFinal": False},
    ]
    live = [
        {"kind": "reply", "id": "m1", "messageID": "m1", "text": "最终回答", "isFinal": False},
        {"kind": "tool", "id": "tool:t2", "callId": "t2", "state": "ok", "summary": "已读取文件",
         "seq": 22, "index": 0},
        {"kind": "reply", "id": "m2", "messageID": "m2", "text": "中间回复", "isFinal": False},
    ]
    merged = merge_live_history_flow(hist, live, closed=True)
    check("build 135 isFinal: last reply from history keeps history policy (tool-call intermediate not promoted)",
          [(e["messageID"], e["isFinal"]) for e in merged if e["kind"] == "reply"]
          == [("m1", True), ("m2", False)])
    # 历史多块 final 在最后 reply 来自历史时保持全部 final。
    hist = [
        {"kind": "reply", "id": "m1-0", "messageID": "m1", "text": "甲", "isFinal": True},
        {"kind": "reply", "id": "m1-1", "messageID": "m1", "text": "乙", "isFinal": True},
    ]
    live = [{"kind": "reply", "id": "m1", "messageID": "m1", "text": "甲乙", "isFinal": False}]
    merged = merge_live_history_flow(hist, live, closed=True)
    check("build 135 isFinal: multi-block history final stays all-final when last reply is history",
          [(e["id"], e["isFinal"]) for e in merged] == [("m1-0", True), ("m1-1", True)])
    # 冷启动历史只有步骤没有回复：live 的最后一条回复被标 final，早先 live 回复不标。
    hist = [{"kind": "tool", "id": "tool:t1", "callId": "t1", "state": "ok", "summary": "已读取文件",
             "seq": 11, "index": 0}]
    live = [
        {"kind": "tool", "id": "tool:t1", "callId": "t1", "state": "ok", "summary": "已读取文件",
         "seq": 11, "index": 0},
        {"kind": "reply", "id": "m1", "messageID": "m1", "text": "前半", "isFinal": False},
        {"kind": "reply", "id": "m2", "messageID": "m2", "text": "最终", "isFinal": False},
    ]
    merged = merge_live_history_flow(hist, live, closed=True)
    check("build 135 isFinal: history without replies -> only the last live reply is final",
          [(e["messageID"], e["isFinal"]) for e in merged if e["kind"] == "reply"]
          == [("m1", False), ("m2", True)])

    # J) 合并终态收口：live 已终态、历史仍 open 时历史 running 且 live 未匹配的步骤不得残留 running。
    hist = [
        h_tool("old-read", state="running", summary="正在读取文件", seq=11, index=0),
        h_think("think:7:12:0", "分析中", state="running", seq=12, index=0),
        {"kind": "retry", "retryId": "r1", "phase": "scheduled", "inFlight": True},
        h_tool("done", state="ok", summary="已写入文件", seq=13, index=0),
    ]
    live = [
        {"kind": "tool", "id": "tool:done", "callId": "done", "state": "ok", "summary": "已写入文件",
         "seq": 13, "index": 0},
        {"kind": "reply", "id": "m1", "messageID": "m1", "text": "最终", "isFinal": False},
    ]
    merged = merge_live_history_flow(hist, live, closed=True)
    check("build 135 closeout: closed merged flow closes history running tool/think/retry that live never matched",
          [e["state"] for e in merged if e["kind"] in ("tool", "reasoning")] == ["stopped", "ok", "ok"]
          and [e["live"] for e in merged if e["kind"] in ("tool", "reasoning")] == [False, False, False]
          and [e["phase"] for e in merged if e["kind"] == "retry"] == ["cancelled"]
          and [e["inFlight"] for e in merged if e["kind"] == "retry"] == [False])
    merged_open = merge_live_history_flow(hist, live, closed=False)
    check("build 135 closeout: open merged flow leaves history running steps untouched",
          merged_open[0]["state"] == "running" and merged_open[1]["state"] == "running"
          and merged_open[2]["phase"] == "scheduled" and merged_open[2]["inFlight"] is True)
    # live 终态（error）覆盖已匹配的历史 running 步骤：不被收口改成 stopped。
    hist = [h_tool("b", state="running", summary="正在读取文件", seq=21, index=0)]
    live = [{"kind": "tool", "id": "tool:b", "callId": "b", "state": "error", "summary": "读取失败",
             "seq": 21, "index": 0}]
    merged = merge_live_history_flow(hist, live, closed=True)
    check("build 135 closeout: live terminal state (error) wins for matched history running step",
          len(merged) == 1 and merged[0]["state"] == "error" and merged[0]["live"] is False)
    # 已匹配但合并闭合时仍 running 的步骤同样收口为 stopped。
    hist = [h_tool("x", state="running", summary="正在运行命令", seq=31, index=0)]
    live = [{"kind": "tool", "id": "tool:x", "callId": "x", "state": "running", "summary": "正在运行命令",
             "seq": 31, "index": 0}]
    merged = merge_live_history_flow(hist, live, closed=True)
    check("build 135 closeout: matched step still running at merged close is closed to stopped",
          len(merged) == 1 and merged[0]["state"] == "stopped" and merged[0]["live"] is False)
    # 未知状态（nil）也收口：工具 → stopped，思考 → ok。
    hist = [
        {"kind": "tool", "id": "tool:u", "callId": "u", "state": None, "summary": "工具",
         "seq": 41, "index": 0},
        {"kind": "reasoning", "id": "think:7:42:0", "summary": "分析", "state": None,
         "seq": 42, "index": 0},
    ]
    merged = merge_live_history_flow(hist, [], closed=True)
    check("build 135 closeout: unknown-state steps also close (tool -> stopped, think -> ok)",
          [e["state"] for e in merged] == ["stopped", "ok"]
          and all(e["live"] is False for e in merged))

    # K) 锚点历史下标非单调（历史/live 顺序不一致）：live-only 条目保守追加末尾，不插到前一个锚点之前。
    hist = [h_tool("b", state="ok", summary="已读取文件", seq=11, index=0),
            h_tool("a", state="ok", summary="已写入文件", seq=12, index=0)]
    live = [
        {"kind": "tool", "id": "tool:a", "callId": "a", "state": "ok", "summary": "已写入文件",
         "seq": 12, "index": 0},
        {"kind": "tool", "id": "tool:x", "callId": "x", "state": "running", "summary": "正在运行命令",
         "seq": 13, "index": 0},
        {"kind": "tool", "id": "tool:b", "callId": "b", "state": "ok", "summary": "已读取文件",
         "seq": 11, "index": 0},
    ]
    merged = merge_live_history_entries(hist, live)
    check("build 135 anchor order: live-only X appended at tail when next anchor precedes previous anchor",
          [e["callId"] for e in merged] == ["b", "a", "x"])
    # 反例：旧「后一个锚点之前」插入会得到 [x, b, a]（X 错跑到 B 之前、早于 A）。
    legacy_anchor_order = ["x", "b", "a"]
    check("build 135 anchor order: old next-anchor insertion result [x, b, a] is the wrong-order counterexample",
          legacy_anchor_order[0] == "x" and [e["callId"] for e in merged] != legacy_anchor_order
          and merged.index(next(e for e in merged if e["callId"] == "x"))
          > merged.index(next(e for e in merged if e["callId"] == "a")))
    # 头部 live-only（无前一个锚点）仍插到其下一个锚点之前；同序正常场景保持原样（见 C）。
    live = [
        {"kind": "tool", "id": "tool:x0", "callId": "x0", "state": "running", "summary": "正在运行命令",
         "seq": 10, "index": 0},
        {"kind": "tool", "id": "tool:a", "callId": "a", "state": "ok", "summary": "已写入文件",
         "seq": 12, "index": 0},
        {"kind": "tool", "id": "tool:b", "callId": "b", "state": "ok", "summary": "已读取文件",
         "seq": 11, "index": 0},
    ]
    merged = merge_live_history_entries(hist, live)
    check("build 135 anchor order: live-only head entry with no previous anchor still inserts before its next anchor",
          [e["callId"] for e in merged] == ["b", "x0", "a"])

    live_src = LIVE_HISTORY_FLOW.read_text(encoding="utf-8")
    check("source: officialTurnFlow uses history+live merge while sending and for stale-history terminal",
          "if let historyFlow = buildOfficialRemoteHistoryFlow(turn: turn) {" in process_src
          and process_src.count("return officialMergedLiveHistoryFlow(history: historyFlow, live: live)") >= 2)
    check("source: merged flow = history base + live overlay with anchor insertion",
          "func officialMergedLiveHistoryFlow(history: OfficialTurnFlow, live: OfficialTurnFlow) -> OfficialTurnFlow" in live_src
          and "var entries = officialMergeLiveHistoryEntries(history: history.timeline.entries," in live_src
          and "var slot = history.count" in live_src
          and "for next in (liveIndex + 1)..<live.count {" in live_src
          and live_src.count("officialMergeLiveHistoryEntries(history: history.timeline.entries,") == 1)
    check("source: merge dedupe keys messageID/callID/think seq+index/summary; no completed->running downgrade",
          "reply.messageID == liveReply.messageID" in live_src
          and "record.step.callID == callID" in live_src
          and "step.summary?.trimmingCharacters(in: .whitespacesAndNewlines) == summary" in live_src
          and 'if liveState == "running", let historyState, historyState != "running"' in live_src
          and 'preferLiveSummary = historyState == "running" || (merged.summary ?? "").isEmpty' in live_src)
    check("source: live think uses active streaming id / streaming-id cleanup, not index-only merge",
          "officialLiveActiveReasoningID" in process_src
          and "officialLiveStreamingReasoningIDs" in process_src
          and "let activeIndex: Int? = officialLiveActiveReasoningID.flatMap" in process_src
          and "return existing.index == step.index" not in process_src
          and "matchedThinkIDs" in process_src
          and "let streamingIDs = officialLiveStreamingReasoningIDs" in process_src
          and "officialLiveStreamingReasoningIDs.removeAll()" in process_src)
    check("source: historical think defaults to ok (open turn does not mark attached completed thoughts running)",
          'if isThink, state == nil { state = "ok" }' in process_src
          and 'if isThink, state == nil { state = open ? "running" : "ok" }' not in process_src)
    asm_idx = process_src.find("func officialLiveApplyAssistantMessage")
    asm_body = process_src[asm_idx:] if asm_idx >= 0 else ""
    asm_end = asm_body.find("internal func officialLiveApplyToolCall")
    if asm_end > 0:
        asm_body = asm_body[:asm_end]
    check("source: assistant/message removes streaming reasoning only when blocks carry reasoning (wire-cut strips it)",
          'hasReasoningBlocks' in asm_body
          and 'entries.removeAll { entry in' in asm_body
          and asm_body.find('if hasReasoningBlocks {') >= 0
          and asm_body.find('if hasReasoningBlocks {') < asm_body.find('entries.removeAll { entry in'))
    check("source: assistant/message without reasoning blocks keeps streaming think and settles it ok",
          'preservedTailReasoning' in asm_body
          and 'guard case .reasoning(var step) = entries[index], streamingIDs.contains(step.id)' in asm_body
          and 'entries.append(contentsOf: preservedTailReasoning)' in asm_body
          and 'step.live = false' in asm_body)

    # ---- build 135：合并边界 P2 的源码不变量（think running 守卫 / 终态收口 / isFinal 归一 / 锚点单调 / SSE steer 收敛） ----
    check("source build 135: think id match requires running/live history when live is running (seq matching untouched)",
          'let liveRunning = ConversationActivitySupport.normalizedState(liveStep.state) == "running"' in live_src
          and "guard case .reasoning(let step) = entry, step.id == liveStep.id else { return false }" in live_src
          and "if liveRunning {" in live_src
          and 'return step.live || ConversationActivitySupport.normalizedState(step.state) == "running"' in live_src
          and live_src.count("let liveRunning") == 1
          and "if let seq = liveStep.seq, let stepIndex = liveStep.index {" in live_src
          and "if case .reasoning(let step) = entry, step.seq == seq, step.index == stepIndex { return index }" in live_src)
    check("source build 135: merged flow closes terminal entries then normalizes isFinal (ordered pipeline)",
          "if !timeline.isOpen { entries = officialCloseMergedTerminalEntries(entries) }" in live_src
          and "entries = officialNormalizeMergedFinalReplies(entries, historyEntries: history.timeline.entries)" in live_src
          and "private func officialCloseMergedTerminalEntries(_ entries: [OfficialTurnEntry]) -> [OfficialTurnEntry] {" in live_src
          and "private func officialNormalizeMergedFinalReplies(_ entries: [OfficialTurnEntry]," in live_src
          and live_src.index("var entries = officialMergeLiveHistoryEntries(history: history.timeline.entries,")
          < live_src.index("if !timeline.isOpen { entries = officialCloseMergedTerminalEntries(entries) }")
          < live_src.index("entries = officialNormalizeMergedFinalReplies(entries, historyEntries: history.timeline.entries)")
          < live_src.index("timeline.entries = entries"))
    check("source build 135: merged closeout mirrors officialLiveClose/history policy (tool->stopped, think->ok, retry->cancelled)",
          'if phase == .running || phase == .preparing || phase == .unknown { record.step.state = "stopped" }' in live_src
          and 'if state == nil || state == "running" { step.state = "ok" }' in live_src
          and "chain.inFlight = false" in live_src
          and "if chain.phase == .scheduled { chain.phase = .cancelled }" in live_src
          and "record.step.live = false" in live_src
          and "step.live = false" in live_src)
    check("source build 135: isFinal normalization promotes only a live-only last reply; history policy kept otherwise",
          "let historyReplyIDs = Set(historyEntries.compactMap { entry -> String? in" in live_src
          and "if case .reply(let reply) = entry { lastReplyID = reply.messageID; break }" in live_src
          and "guard let lastReplyID, !historyReplyIDs.contains(lastReplyID) else { return entries }" in live_src
          and "let isFinal = reply.messageID == lastReplyID" in live_src
          and "OfficialReplyRecord(id: reply.id, messageID: reply.messageID," in live_src)
    check("source build 135: anchor insertion guards non-monotonic history indices by appending to tail",
          "var previousAnchor: Int?" in live_src
          and "if let matched = matches[liveIndex] {" in live_src
          and "if let previousAnchor, matched < previousAnchor { inverted = true }" in live_src
          and "if inverted { slot = history.count }" in live_src
          and "previousAnchor = matched" in live_src)
    sse_src = (ROOT / "HarnessMobile" / "RemoteConversationStore+SSE.swift").read_text(encoding="utf-8")
    accept_idx = sse_src.find("private func applyAcceptedBusyQueueAction")
    accept_body = sse_src[accept_idx:sse_src.find("private func handleBusyQueueActionFailure", accept_idx)] \
        if accept_idx >= 0 else ""
    senddraft_src = (ROOT / "HarnessMobile" / "RemoteConversationStore+SendDraft.swift").read_text(encoding="utf-8")
    check("source build 135: SSE steer receipt calls recordSteerInterruptBaseline helper (inline duplicate removed)",
          "recordSteerInterruptBaseline()" in accept_body
          and "steerInterruptBaselineTurn = max(" not in accept_body
          and "let currentTurn = [rawLiveActivityGroup?.turn, streamingDraftTurn]" not in accept_body
          and "case .steer:" in accept_body
          and "queuedBusyItems.removeAll { $0.id == itemID }" in accept_body)
    check("source build 135: recordSteerInterruptBaseline helper keeps same semantics (no turn -> no baseline; max)",
          "internal func recordSteerInterruptBaseline() {" in senddraft_src
          and "let currentTurn = [rawLiveActivityGroup?.turn, streamingDraftTurn].compactMap { $0 }.max()" in senddraft_src
          and "guard let currentTurn else { return }" in senddraft_src
          and "steerInterruptBaselineTurn = max(steerInterruptBaselineTurn ?? 0, currentTurn)" in senddraft_src)
    print("ALL OFFICIAL PROCESS REPLAY CHECKS PASSED")


if __name__ == "__main__":
    main()
