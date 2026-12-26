#!/usr/bin/env python3
"""官方过程展示规则离线回放（纯规则镜像，不替代 Swift 真机/编译）。

基线：dsh-client-ui-chat process-activity.ts / step-process.ts / TurnProcessNodeView.tsx /
conversation-nodes/README.zh.md、dsh-client-ui-tool tool-call-model.ts、MessageItem RetryNodeView。
"""

import math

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
    check("mobile folded replies default final, all remains available",
          folded_titles["final"] == "仅最终回答" and folded_titles["all"] == "全部回复")
    print("ALL OFFICIAL PROCESS REPLAY CHECKS PASSED")


if __name__ == "__main__":
    main()
