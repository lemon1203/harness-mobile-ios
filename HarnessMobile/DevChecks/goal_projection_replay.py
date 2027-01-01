#!/usr/bin/env python3
"""build 135 远程 Goal/Todo 投影回放：`session/projection` 解析/整帧/seq 单调/基线竞态 + `/session/goal` 动作体 + 游标排除 + Swift 接线源码不变量。

纯逻辑镜像 `HarnessMobile/AIHubGoalRules.swift`（与 `AIHubGoalRulesTests.swift` 同口径）：
- 插件 `session/projection` 帧 `{type, sessionId, seq, values}`；`values.goal` = null 或 `{goal:{id,revision,objective,phase,blockedReason?,maxGoalRounds},...}`；
- `values.todos` = null 或 `[{content,status}]`（pending/in_progress/completed）；
- `POST /api/mobile/v1/session/goal`（input 档）action ∈ pause/resume/edit/clear（无 complete），ref={id,revision} CAS；
- 错误按宿主 `dsh-goal` 的 `error.code`（GOAL_STALE_REVISION / GOAL_NOT_FOUND / GOAL_INVALID_TRANSITION / GOAL_AGENT_NOT_LIVE 等）分类；
- `session/projection` 的 seq 是投影 asOfSeq，不推进 SSE 续传游标。

另外检查 Swift 接线源码不变量（不编译 Swift，仅源码级）。
"""

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "HarnessMobile"
TESTS = ROOT / "HarnessMobileTests"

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


# ---------------------------------------------------------------------------
# 纯逻辑镜像（对齐 AIHubGoalRules.swift）
# ---------------------------------------------------------------------------

PHASES = ("active", "paused", "blocked", "complete")
TODO_STATUSES = ("pending", "in_progress", "completed")
SUPPORTED_ACTIONS = ("pause", "resume", "edit", "clear")


def int_value(raw):
    if isinstance(raw, bool):
        return None
    if isinstance(raw, int):
        return raw
    if isinstance(raw, float) and raw == raw and raw not in (float("inf"), float("-inf")):
        return int(raw)
    return None


def parse_goal_summary(raw):
    if not isinstance(raw, dict):
        return None
    obj = raw
    nested = raw.get("goal")
    if isinstance(nested, dict):
        obj = nested
    goal_id = obj.get("id")
    objective = obj.get("objective")
    phase = obj.get("phase")
    if not isinstance(goal_id, str) or not goal_id:
        return None
    if not isinstance(objective, str) or not objective:
        return None
    if not isinstance(phase, str) or not phase or phase == "complete":
        return None
    revision = int_value(obj.get("revision"))
    if revision is None:
        revision = 0
    blocked = None
    reason = obj.get("blockedReason")
    if isinstance(reason, dict) and isinstance(reason.get("message"), str):
        blocked = reason["message"]
    return {
        "id": goal_id,
        "revision": revision,
        "objective": objective,
        "phase": phase,
        "blockedMessage": blocked,
    }


def parse_goal(values):
    raw = values.get("goal")
    if not isinstance(raw, dict):
        return None
    return parse_goal_summary(raw)


def parse_todos(values):
    raw = values.get("todos")
    # Swift `as? [JSONObject]`：任一项不是对象时整组 cast 失败 → 空数组。
    if not isinstance(raw, list) or not all(isinstance(item, dict) for item in raw):
        return []
    result = []
    for item in raw:
        content = item.get("content")
        status = item.get("status")
        if not isinstance(content, str) or not content:
            continue
        if not isinstance(status, str) or status not in TODO_STATUSES:
            continue
        result.append({"content": content, "status": status})
    return result


def parse_action_goal_response(reply, action):
    """返回 (status, goal)：status ∈ goal/cleared/invalid。"""
    if action == "clear":
        return ("cleared", None)
    if not isinstance(reply, dict):
        return ("invalid", None)
    obj = reply
    nested = reply.get("goal")
    if isinstance(nested, dict):
        obj = nested
    goal_id = obj.get("id")
    objective = obj.get("objective")
    phase = obj.get("phase")
    if not isinstance(goal_id, str) or not goal_id:
        return ("invalid", None)
    if not isinstance(objective, str) or not objective:
        return ("invalid", None)
    if not isinstance(phase, str) or not phase:
        return ("invalid", None)
    if phase == "complete":
        return ("cleared", None)
    revision = int_value(obj.get("revision"))
    if revision is None:
        revision = 0
    blocked = None
    reason = obj.get("blockedReason")
    if isinstance(reason, dict) and isinstance(reason.get("message"), str):
        blocked = reason["message"]
    return ("goal", {"id": goal_id, "revision": revision, "objective": objective,
                     "phase": phase, "blockedMessage": blocked})


def parse_projection_frame(payload):
    if not isinstance(payload, dict) or payload.get("type") != "session/projection":
        return None
    sid = payload.get("sessionId")
    if not isinstance(sid, str) or not sid:
        return None
    values = payload.get("values")
    if not isinstance(values, dict):
        return None
    seq = int_value(payload.get("seq"))
    if seq is not None and seq < 0:
        seq = None
    return {
        "sessionID": sid,
        "seq": seq,
        "goal": parse_goal(values),
        "todos": parse_todos(values),
    }


def action_body(session_id, action, ref, objective=None):
    """返回 (body, error)；error 为 AIHubGoalValidationError 对应字符串。"""
    if action not in SUPPORTED_ACTIONS:
        return None, "emptySessionID"
    sid = (session_id or "").strip()
    if not sid:
        return None, "emptySessionID"
    gid = (ref.get("id") or "").strip() if isinstance(ref, dict) else ""
    if not gid:
        return None, "emptyGoalID"
    revision = ref.get("revision") if isinstance(ref, dict) else None
    if not isinstance(revision, int) or isinstance(revision, bool) or revision < 1:
        return None, "invalidRevision"
    body = {"sessionId": sid, "action": action, "ref": {"id": gid, "revision": revision}}
    if action == "edit":
        trimmed = (objective or "").strip()
        if not trimmed:
            return None, "emptyObjective"
        body["objective"] = trimmed
    return body, None


def failure_kind(status_code=None, code=None):
    normalized = (code or "").strip().upper()
    by_code = {
        "GOAL_STALE_REVISION": "staleRevision",
        "GOAL_NOT_FOUND": "goalNotFound",
        "GOAL_INVALID_TRANSITION": "invalidTransition",
        "GOAL_AGENT_NOT_LIVE": "agentNotLive",
        "GOAL_INVALID_OBJECTIVE": "invalidObjective",
        "GOAL_INVALID_EDIT": "invalidObjective",
        "GOAL_INVALID_MAX_ROUNDS": "invalidObjective",
        "GOAL_ALREADY_EXISTS": "alreadyExists",
        "GOAL_STATE_CORRUPT": "stateCorrupt",
        "SESSION-NOT-FOUND": "sessionNotFound",
        "PERMISSION-DENIED": "permissionDenied",
    }
    if normalized in by_code:
        return by_code[normalized]
    if status_code == 403:
        return "permissionDenied"
    if status_code == 404:
        return "sessionNotFound"
    if status_code == 408:
        return "notConfirmed"
    if status_code is not None and status_code >= 500:
        return "notConfirmed"
    if status_code in (400, 409, 422):
        return "badRequest"
    return "other"


def should_refresh(kind):
    return kind in ("staleRevision", "goalNotFound", "invalidTransition")


def action_message(action, kind, raw=""):
    verb = {"pause": "暂停目标", "resume": "恢复目标", "edit": "编辑目标", "clear": "清除目标"}[action]
    detail = (raw or "").strip()
    if kind == "staleRevision":
        return f"{verb}失败：目标版本已变化（可能已在其它端更新），已刷新状态，请确认最新目标后重试。"
    if kind == "goalNotFound":
        return f"{verb}失败：目标不存在或已被清除，已刷新状态。"
    if kind == "invalidTransition":
        return f"{verb}失败：当前目标阶段不支持该操作（无效的状态转换），已按最新投影刷新。"
    if kind == "agentNotLive":
        return f"{verb}失败：电脑端该会话当前没有活动 Agent，无法修改目标。"
    if kind == "invalidObjective":
        return f"{verb}失败：目标内容无效（不能为空或格式不合法）。"
    if kind == "alreadyExists":
        return f"{verb}失败：当前会话已有进行中的目标。"
    if kind == "stateCorrupt":
        return f"{verb}失败：电脑端目标状态异常，无法完成操作。"
    if kind == "sessionNotFound":
        return f"{verb}失败：远程会话不存在或已在电脑端删除。"
    if kind == "permissionDenied":
        return f"{verb}失败：{detail or '当前配对权限不足（需要 input 权限）。'}"
    if kind == "badRequest":
        return f"{verb}失败：{detail or '电脑端拒绝了该请求。'}"
    if kind == "notConfirmed":
        return f"{verb}结果尚未确认（{detail or '网络或响应异常'}）；请以最新目标状态为准。"
    return f"{verb}失败：{detail or '未知错误'}"


def cursor_advancing_seq(frame_type, payload_seq):
    if not frame_type:
        return None
    if frame_type == "session/projection":
        return None
    if not isinstance(payload_seq, int) or isinstance(payload_seq, bool) or payload_seq <= 0:
        return None
    return payload_seq


class GoalProjectionState:
    """AIHubGoalProjectionState 的 Python 镜像（stats 基线 / SSE 整帧 / 动作响应 / 令牌）。"""

    def __init__(self, session_id=None):
        self.session_id = session_id or None
        self.last_seq = None
        self.goal = None
        self.todos = []
        self.action_token = None

    def reset(self, session_id=None):
        self.session_id = session_id or None
        self.last_seq = None
        self.goal = None
        self.todos = []
        self.action_token = None

    def _ensure_session(self, expected):
        if self.session_id != expected:
            self.reset(expected)
            return True
        return False

    def _overwrite(self, goal, todos):
        goal_changed = self.goal != goal
        todos_changed = self.todos != todos
        self.goal = goal
        self.todos = todos
        return ("applied", goal_changed, todos_changed)

    def apply_stats_baseline(self, session_id, values, seq_at_request_start):
        if not session_id:
            return ("ignored", "emptySession")
        previous_goal, previous_todos = self.goal, self.todos
        switched = self._ensure_session(session_id)
        if not switched and self.last_seq != seq_at_request_start:
            return ("ignored", "supersededByStream")
        result = self._overwrite(parse_goal(values), parse_todos(values))
        if switched:
            return ("applied", previous_goal != self.goal, previous_todos != self.todos)
        return result

    def apply_stream_frame(self, payload, expected_session_id):
        if not expected_session_id:
            return ("ignored", "emptySession")
        raw_sid = payload.get("sessionId") if isinstance(payload, dict) else None
        if not isinstance(raw_sid, str) or not raw_sid:
            return ("ignored", "malformed")
        if raw_sid != expected_session_id:
            return ("ignored", "sessionMismatch")
        frame = parse_projection_frame(payload)
        if frame is None:
            return ("ignored", "malformed")
        previous_goal, previous_todos = self.goal, self.todos
        switched = self._ensure_session(expected_session_id)
        seq = frame["seq"]
        if seq is not None and self.last_seq is not None and seq < self.last_seq:
            return ("ignored", "staleSeq")
        result = self._overwrite(frame["goal"], frame["todos"])
        if seq is not None:
            self.last_seq = max(self.last_seq, seq) if self.last_seq is not None else seq
        if switched:
            return ("applied", previous_goal != self.goal, previous_todos != self.todos)
        return result

    def apply_action_response(self, session_id, goal, seq_at_request_start):
        if not session_id:
            return ("ignored", "emptySession")
        previous_goal, previous_todos = self.goal, self.todos
        switched = self._ensure_session(session_id)
        if not switched and self.last_seq != seq_at_request_start:
            return ("ignored", "supersededByStream")
        changed = previous_goal != goal
        self.goal = goal
        if switched:
            return ("applied", previous_goal != self.goal, previous_todos != self.todos)
        return ("applied", changed, False)

    def begin_action(self):
        if self.action_token is not None:
            return None
        token = object()
        self.action_token = token
        return token

    def is_current_action(self, token):
        return self.action_token is not None and self.action_token is token

    def finish_action(self, token):
        if self.action_token is token:
            self.action_token = None

    def invalidate_action(self):
        self.action_token = None


# ---------------------------------------------------------------------------
# 场景断言
# ---------------------------------------------------------------------------

def nested_goal(goal_id="g1", revision=2, objective="修复 bug", phase="active", blocked=None):
    goal = {"id": goal_id, "revision": revision, "objective": objective, "phase": phase}
    if blocked is not None:
        goal["blockedReason"] = {"code": "x", "message": blocked}
    return {"goal": goal, "roundsStarted": 1, "createdAt": 1_700_000_000_000, "updatedAt": 1_700_000_001_000}


def values_of(goal=None, todos=None, include_goal=True, include_todos=True):
    values = {}
    if include_goal:
        values["goal"] = goal
    if include_todos:
        values["todos"] = todos
    return values


def frame(session_id="s1", seq=7, values=None):
    payload = {"type": "session/projection", "sessionId": session_id, "values": values if values is not None else {}}
    if seq is not None:
        payload["seq"] = seq
    return payload


def run_scenarios():
    # 1) values.goal 嵌套投影 + blockedReason.message
    g = parse_goal(values_of(goal=nested_goal(revision=4, objective="完成迁移", phase="blocked", blocked="等审批")))
    check("parseGoal nested projection shape",
          g == {"id": "g1", "revision": 4, "objective": "完成迁移", "phase": "blocked", "blockedMessage": "等审批"})

    # 2) null / 缺失 / complete / 坏字段 → None
    ok = (parse_goal(values_of(goal=None)) is None and parse_goal({}) is None
          and parse_goal(values_of(goal=nested_goal(phase="complete"))) is None
          and parse_goal(values_of(goal={"goal": {"id": "g1", "phase": "active"}})) is None
          and parse_goal(values_of(goal={"goal": {"id": "", "objective": "x", "phase": "active"}})) is None
          and parse_goal(values_of(goal={"goal": {"id": "g1", "objective": "", "phase": "active"}})) is None
          and parse_goal(values_of(goal="oops")) is None)
    check("parseGoal rejects null/missing/complete/bad fields", ok)

    # 3) GoalView 扁平形状（动作成功响应）
    flat = parse_goal_summary({"id": "g9", "revision": 3, "objective": "跑测试", "phase": "paused", "ok": True, "maxGoalRounds": 5})
    check("parseGoalSummary accepts flat GoalView shape",
          flat == {"id": "g9", "revision": 3, "objective": "跑测试", "phase": "paused", "blockedMessage": None})

    # 4) todos 过滤 / null / 非对象整组失败
    todos = [
        {"content": "第一步", "status": "completed"},
        {"content": "第二步", "status": "in_progress"},
        {"content": "第三步", "status": "pending"},
        {"content": "坏状态", "status": "done"},
        {"content": "", "status": "pending"},
        {"status": "pending"},
    ]
    parsed = parse_todos(values_of(todos=todos))
    check("parseTodos filters invalid status/content and null",
          parsed == [{"content": "第一步", "status": "completed"},
                     {"content": "第二步", "status": "in_progress"},
                     {"content": "第三步", "status": "pending"}]
          and parse_todos(values_of(todos=None)) == []
          and parse_todos({}) == []
          and parse_todos(values_of(todos=["oops"])) == [])

    # 5) 帧解析：seq 非负整数；负 seq / 缺 seq → None；形状不符 → None
    f = parse_projection_frame(frame(seq=12, values=values_of(goal=nested_goal(), todos=[{"content": "a", "status": "pending"}])))
    check("parseProjectionFrame keeps seq and whole values",
          f == {"sessionID": "s1", "seq": 12,
                "goal": {"id": "g1", "revision": 2, "objective": "修复 bug", "phase": "active", "blockedMessage": None},
                "todos": [{"content": "a", "status": "pending"}]})
    check("parseProjectionFrame rejects malformed and drops negative seq",
          parse_projection_frame({"type": "session/queue", "sessionId": "s1", "seq": 1, "values": {}}) is None
          and parse_projection_frame({"type": "session/projection", "sessionId": "", "seq": 1, "values": {}}) is None
          and parse_projection_frame({"type": "session/projection", "sessionId": "s1", "seq": 1}) is None
          and parse_projection_frame({"type": "session/projection", "sessionId": "s1", "seq": 1, "values": "oops"}) is None
          and parse_projection_frame(frame(seq=-3, values={}))["seq"] is None
          and parse_projection_frame(frame(seq=None, values={}))["seq"] is None)

    # 6) 整帧应用 + null 覆盖
    state = GoalProjectionState()
    r1 = state.apply_stream_frame(frame(seq=5, values=values_of(goal=nested_goal(), todos=[{"content": "a", "status": "pending"}])), "s1")
    check("stream frame applies whole values",
          r1 == ("applied", True, True) and state.goal["id"] == "g1" and len(state.todos) == 1 and state.last_seq == 5)
    r2 = state.apply_stream_frame(frame(seq=6, values=values_of(goal=None, todos=None)), "s1")
    check("null goal/todos overwrite to nil/empty",
          r2 == ("applied", True, True) and state.goal is None and state.todos == [] and state.last_seq == 6)

    # 7) seq 单调：旧 seq 丢弃；相等幂等
    state = GoalProjectionState()
    state.apply_stream_frame(frame(seq=8, values=values_of(goal=nested_goal(revision=8))), "s1")
    stale = state.apply_stream_frame(frame(seq=7, values=values_of(goal=nested_goal(revision=7))), "s1")
    check("stale seq dropped without regressing",
          stale == ("ignored", "staleSeq") and state.goal["revision"] == 8 and state.last_seq == 8)
    same = state.apply_stream_frame(frame(seq=8, values=values_of(goal=nested_goal(revision=8))), "s1")
    check("equal seq idempotent", same == ("applied", False, False) and state.last_seq == 8)

    # 8) 其它会话 / 畸形帧忽略
    state = GoalProjectionState()
    state.apply_stream_frame(frame(seq=3, values=values_of(goal=nested_goal())), "s1")
    other = state.apply_stream_frame(frame(session_id="s2", seq=99, values=values_of(goal=nested_goal(goal_id="g2"))), "s1")
    malformed = state.apply_stream_frame({"type": "session/projection", "sessionId": "s1"}, "s1")
    check("other session and malformed frames ignored",
          other == ("ignored", "sessionMismatch") and malformed == ("ignored", "malformed")
          and state.goal["id"] == "g1" and state.last_seq == 3)

    # 9) 切会话清空旧投影；reset 解绑
    state = GoalProjectionState()
    state.apply_stream_frame(frame(seq=20, values=values_of(goal=nested_goal(goal_id="old"), todos=[{"content": "old", "status": "pending"}])), "s1")
    switched = state.apply_stream_frame(frame(session_id="s2", seq=1, values=values_of(goal=None, todos=None)), "s2")
    check("switching session resets old projection",
          switched == ("applied", True, True) and state.goal is None and state.todos == []
          and state.session_id == "s2" and state.last_seq == 1)
    state.reset()
    check("reset unbinds session and clears seq", state.session_id is None and state.last_seq is None)

    # 10) stats 基线：无新帧时应用
    state = GoalProjectionState()
    base = state.apply_stats_baseline("s1", values_of(goal=nested_goal(), todos=[{"content": "a", "status": "in_progress"}]), None)
    check("stats baseline applies when no newer stream frame",
          base == ("applied", True, True) and state.goal["id"] == "g1" and len(state.todos) == 1 and state.last_seq is None)

    # 11) stats 基线：请求期间 SSE 先到 → 迟到基线丢弃（不倒退/不闪烁）
    state = GoalProjectionState()
    seq_at_start = state.last_seq
    state.apply_stream_frame(frame(seq=9, values=values_of(goal=nested_goal(revision=9, objective="新目标"))), "s1")
    late = state.apply_stats_baseline("s1", values_of(goal=nested_goal(revision=8, objective="旧目标")), seq_at_start)
    check("stats baseline discarded when stream advanced during request",
          late == ("ignored", "supersededByStream") and state.goal["revision"] == 9
          and state.goal["objective"] == "新目标" and state.last_seq == 9)

    # 12) stats 基线：SSE 先到但 seq 未变（请求开始于帧后）→ 允许应用
    state = GoalProjectionState()
    state.apply_stream_frame(frame(seq=9, values=values_of(goal=nested_goal(revision=9))), "s1")
    seq_at_start = state.last_seq
    same_seq = state.apply_stats_baseline("s1", values_of(goal=nested_goal(revision=9, objective="基线同版")), seq_at_start)
    check("stats baseline after stream frame applies when seq unchanged",
          same_seq == ("applied", True, False) and state.goal["objective"] == "基线同版" and state.last_seq == 9)

    # 13) 动作成功响应：期间无新投影帧 → 用响应（不乐观，等响应）
    state = GoalProjectionState()
    state.apply_stats_baseline("s1", values_of(goal=nested_goal(revision=1), todos=[{"content": "a", "status": "pending"}]), None)
    seq_at_start = state.last_seq
    paused = {"id": "g1", "revision": 2, "objective": "修复 bug", "phase": "paused", "blockedMessage": None}
    applied = state.apply_action_response("s1", paused, seq_at_start)
    check("action response applies when no newer stream frame",
          applied == ("applied", True, False) and state.goal == paused and len(state.todos) == 1)

    # 14) 动作期间 SSE 已推进 → 响应被忽略，以投影为准
    state = GoalProjectionState()
    state.apply_stream_frame(frame(seq=4, values=values_of(goal=nested_goal(revision=4))), "s1")
    seq_at_start = state.last_seq
    state.apply_stream_frame(frame(seq=5, values=values_of(goal=nested_goal(revision=5, objective="SSE 最新"))), "s1")
    stale_response = {"id": "g1", "revision": 4, "objective": "旧响应", "phase": "paused", "blockedMessage": None}
    ignored = state.apply_action_response("s1", stale_response, seq_at_start)
    check("action response ignored when stream frame arrived during action",
          ignored == ("ignored", "supersededByStream") and state.goal["revision"] == 5
          and state.goal["objective"] == "SSE 最新")

    # 15) clear 响应 nil + 在途令牌（同一时间一个；finish/invalidate/reset 防串）
    state = GoalProjectionState()
    state.apply_stream_frame(frame(seq=2, values=values_of(goal=nested_goal())), "s1")
    token = state.begin_action()
    second = state.begin_action()
    current_before = state.is_current_action(token)
    state.finish_action(token)
    cleared = state.apply_action_response("s1", None, 2)
    token2 = state.begin_action()
    state.invalidate_action()
    token3 = state.begin_action()
    state.reset()
    check("clear response sets nil and action token guards in-flight",
          token is not None and second is None and current_before
          and not state.is_current_action(token) and state.action_token is None
          and cleared == ("applied", True, False) and token2 is not None
          and not state.is_current_action(token2) and token3 is not None
          and state.action_token is None and not state.is_current_action(token3))

    # 16) 动作体：pause/resume/clear 不带 objective；edit trim objective
    ref = {"id": "g1", "revision": 3}
    bodies_ok = True
    for action in ("pause", "resume", "clear"):
        body, err = action_body(" s1 ", action, ref, None)
        bodies_ok = bodies_ok and err is None and body == {"sessionId": "s1", "action": action, "ref": {"id": "g1", "revision": 3}}
    edit_body, edit_err = action_body("s1", "edit", {"id": "g1", "revision": 1}, "  新目标  \n")
    check("action bodies match plugin contract (no complete)",
          bodies_ok and edit_err is None and edit_body == {"sessionId": "s1", "action": "edit",
                                                            "ref": {"id": "g1", "revision": 1}, "objective": "新目标"}
          and "complete" not in SUPPORTED_ACTIONS)

    # 16b) 动作回执归一化：GoalView 平铺 / complete 视作清除 / clear 墓碑 / 缺字段 invalid
    parsed_paused = parse_action_goal_response(
        {"ok": True, "id": "g1", "revision": 2, "objective": "跑测试", "phase": "paused"}, "pause")
    parsed_complete = parse_action_goal_response(
        {"ok": True, "id": "g1", "revision": 3, "objective": "跑测试", "phase": "complete"}, "edit")
    parsed_clear = parse_action_goal_response({"ok": True, "id": "g1", "revision": 4}, "clear")
    check("action response normalization (GoalView / complete / tombstone / invalid)",
          parsed_paused == ("goal", {"id": "g1", "revision": 2, "objective": "跑测试",
                                     "phase": "paused", "blockedMessage": None})
          and parsed_complete == ("cleared", None)
          and parsed_clear == ("cleared", None)
          and parse_action_goal_response({"ok": True}, "resume") == ("invalid", None)
          and parse_action_goal_response({}, "edit") == ("invalid", None))

    # 17) 本地校验：空 sessionId / 空 goal id / revision<1 / edit 空 objective
    checks_ok = True
    for bad in (("  ", "pause", {"id": "g1", "revision": 1}, None, "emptySessionID"),
                ("s1", "pause", {"id": "  ", "revision": 1}, None, "emptyGoalID"),
                ("s1", "pause", {"id": "g1", "revision": 0}, None, "invalidRevision"),
                ("s1", "edit", {"id": "g1", "revision": 1}, "   ", "emptyObjective"),
                ("s1", "edit", {"id": "g1", "revision": 1}, None, "emptyObjective")):
        _, err = action_body(bad[0], bad[1], bad[2], bad[3])
        checks_ok = checks_ok and err == bad[4]
    check("action body validation rejects bad input locally", checks_ok)

    # 18) 错误码分类（宿主 dsh-goal 真实 code）与状态码兜底
    code_cases = {
        "GOAL_STALE_REVISION": "staleRevision",
        "GOAL_NOT_FOUND": "goalNotFound",
        "GOAL_INVALID_TRANSITION": "invalidTransition",
        "GOAL_AGENT_NOT_LIVE": "agentNotLive",
        "GOAL_INVALID_OBJECTIVE": "invalidObjective",
        "GOAL_INVALID_EDIT": "invalidObjective",
        "GOAL_INVALID_MAX_ROUNDS": "invalidObjective",
        "GOAL_ALREADY_EXISTS": "alreadyExists",
        "GOAL_STATE_CORRUPT": "stateCorrupt",
    }
    by_code_ok = all(failure_kind(400, code) == kind for code, kind in code_cases.items())
    check("failure kinds map host error.code (case/space normalized)",
          by_code_ok and failure_kind(400, " goal_stale_revision ") == "staleRevision"
          and failure_kind(400, "PERMISSION-DENIED") == "permissionDenied"
          and failure_kind(404, "session-not-found") == "sessionNotFound")
    check("failure kinds status fallback",
          failure_kind(403, None) == "permissionDenied" and failure_kind(403, "forbidden") == "permissionDenied"
          and failure_kind(404, None) == "sessionNotFound" and failure_kind(408, None) == "notConfirmed"
          and failure_kind(500, None) == "notConfirmed" and failure_kind(502, "bad-gateway") == "notConfirmed"
          and failure_kind(400, "bad-request") == "badRequest" and failure_kind(409, None) == "badRequest"
          and failure_kind(429, None) == "other" and failure_kind(None, None) == "other")

    # 19) 文案 / 刷新策略
    msg_cases_ok = (
        action_message("pause", "staleRevision").startswith("暂停目标失败：目标版本已变化")
        and action_message("edit", "agentNotLive").startswith("编辑目标失败：电脑端该会话当前没有活动 Agent")
        and action_message("clear", "permissionDenied", "需要 input").startswith("清除目标失败：需要 input")
        and action_message("resume", "notConfirmed", "offline").startswith("恢复目标结果尚未确认（offline）")
        and action_message("edit", "badRequest", "edit 需要非空 objective").startswith("编辑目标失败：edit 需要非空 objective")
    )
    check("action error messages preserve real reasons", msg_cases_ok)
    check("refresh policy: stale/not-found/transition refresh, others keep",
          should_refresh("staleRevision") and should_refresh("goalNotFound") and should_refresh("invalidTransition")
          and not should_refresh("agentNotLive") and not should_refresh("permissionDenied")
          and not should_refresh("notConfirmed") and not should_refresh("badRequest"))

    # 20) 续传游标排除 session/projection
    check("cursor excludes session/projection, keeps real event seqs",
          cursor_advancing_seq("session/projection", 42) is None
          and cursor_advancing_seq("session/event", 42) == 42
          and cursor_advancing_seq("turn/end", 7) == 7
          and cursor_advancing_seq("session/queue", None) is None
          and cursor_advancing_seq("session/heartbeat", 0) is None
          and cursor_advancing_seq(None, 5) is None
          and cursor_advancing_seq("", 5) is None
          and cursor_advancing_seq("assistant/chunk", -1) is None)


# ---------------------------------------------------------------------------
# Swift / 源码不变量
# ---------------------------------------------------------------------------


def run_source_invariants():
    rules = read("HarnessMobile/AIHubGoalRules.swift")
    goal_store = read("HarnessMobile/RemoteConversationStore+Goal.swift")
    client_goal = read("HarnessMobile/AIHubDirectClient+Goal.swift")
    sse = read("HarnessMobile/RemoteConversationStore+SSE.swift")
    models = read("HarnessMobile/RemoteConversationStore+ModelsPermissions.swift")
    store = read("HarnessMobile/RemoteConversationStore.swift")
    lifecycle = read("HarnessMobile/RemoteConversationStore+Lifecycle.swift")
    backend = read("HarnessMobile/AgentBackend.swift")
    protocol_file = read("HarnessMobile/ConversationStoreProtocol.swift")
    chatview = read("HarnessMobile/ChatView.swift")
    palette = read("HarnessMobile/CommandPaletteView.swift")
    gobar = read("HarnessMobile/GoalBarView.swift")
    todo = read("HarnessMobile/TodoPanelView.swift")
    project = read("project.yml")

    # AIHubGoalRules 纯规则与 reducer
    for needle in ['static func parseGoal(',
                   'static func parseGoalSummary(',
                   'static func parseTodos(',
                   'static func parseProjectionFrame(',
                   'static func parseActionGoalResponse(',
                   'static func actionBody(',
                   'static func failureKind(statusCode: Int?, code: String?) -> AIHubGoalFailureKind',
                   'static func failureKind(for error: Error) -> AIHubGoalFailureKind',
                   'static func actionError(for error: Error, action: AIHubGoalAction) -> AIHubGoalActionError',
                   'static func shouldRefreshProjection(after kind: AIHubGoalFailureKind) -> Bool',
                   'static func cursorAdvancingSeq(type: String?, payloadSeq: Int?) -> Int?',
                   'struct AIHubGoalProjectionState: Equatable',
                   'mutating func applyStatsBaseline(',
                   'mutating func applyStreamFrame(',
                   'mutating func applyActionResponse(',
                   'mutating func beginAction() -> UUID?',
                   'case staleRevision', 'case goalNotFound', 'case invalidTransition',
                   'case agentNotLive', 'case invalidObjective', 'case permissionDenied',
                   'case "GOAL_STALE_REVISION": return .staleRevision',
                   'case "GOAL_NOT_FOUND": return .goalNotFound',
                   'case "GOAL_INVALID_TRANSITION": return .invalidTransition',
                   'case "GOAL_AGENT_NOT_LIVE": return .agentNotLive',
                   'case "GOAL_INVALID_OBJECTIVE", "GOAL_INVALID_EDIT", "GOAL_INVALID_MAX_ROUNDS": return .invalidObjective',
                   'guard type != "session/projection" else { return nil }']:
        check(f"rules source: {needle}", needle in rules)
    check("rules source: no complete goal action (plugin has none)",
          'case complete' not in rules and 'case "complete"' not in rules)

    # AIHubDirectClient.goalAction 契约
    for needle in ['func goalAction(sessionId: String,',
                   'action: AIHubGoalAction,',
                   'ref: AIHubGoalRef,',
                   'objective: String? = nil',
                   'path: "session/goal"',
                   'AIHubGoalRules.actionBody(sessionId: sessionId,',
                   'send(method: "POST", path: "session/goal", jsonBody: body)']:
        check(f"client source: {needle}", needle in client_goal)

    # store 状态与 SSE 接线
    check("store: goal/todos published + projection state",
          '@Published internal(set) var goal: SessionGoal?' in store
          and '@Published internal(set) var todos: [SessionTodoItem] = []' in store
          and 'internal var goalProjection = AIHubGoalProjectionState()' in store)
    check("models/permissions: placeholder goal/todos and goal stubs removed",
          'var goal: SessionGoal? { nil }' not in models
          and 'var todos: [SessionTodoItem] { [] }' not in models
          and '远程会话暂不支持暂停目标' not in models)
    for needle in ['self.applyGoalStatsBaseline(projections, sessionID: sid, seqAtRequestStart: projectionSeqAtStart)',
                   'let projectionSeqAtStart = self.goalProjection.lastSeq',
                   'let projections = try await client.sessionStats(sessionId: sid)']:
        check(f"stats baseline source: {needle}", needle in models)

    for needle in ['case "session/projection":',
                   'applyGoalProjectionFrame(payload)',
                   'AIHubGoalRules.cursorAdvancingSeq(type: event.type, payloadSeq: event.seq)',
                   'resetGoalProjection(reason: "resync")']:
        check(f"sse source: {needle}", needle in sse)
    check("sse cursor: no unguarded seq advance in stream loop",
          'if let seq = event.seq, seq > streamCursor' not in sse)
    loop = sse[sse.index('internal func runStreamLoop'):sse.index('private func handleStreamFailure')]
    check("sse cursor: single guarded assignment inside stream loop",
          loop.count('streamCursor =') == 1
          and loop.index('cursorAdvancingSeq') < loop.index('streamCursor =') < loop.index('applyStreamEvent(event)'))

    for needle in ['func applyGoalStatsBaseline(',
                   'func applyGoalProjectionFrame(',
                   'func resetGoalProjection(reason: String)',
                   'guard goalProjection.isCurrentAction(token), sessionID == sid else {',
                   'guard let token = goalProjection.beginAction() else {',
                   'let ref = AIHubGoalRef(id: current.id, revision: current.revision)',
                   'let seqAtRequestStart = goalProjection.lastSeq',
                   'goalProjection.applyActionResponse(sessionID: sid,',
                   'AIHubGoalRules.parseActionGoalResponse(reply, action: action)',
                   'AIHubGoalRules.actionError(for: error, action: action)',
                   'if AIHubGoalRules.shouldRefreshProjection(after: mapped.kind) {',
                   'scheduleStatsRefresh()',
                   'func editGoal(objective: String) async throws',
                   'func pauseGoal() async throws', 'func resumeGoal() async throws', 'func clearGoal() async throws',
                   'if goalChanged {', 'if todosChanged {']:
        check(f"store goal source: {needle}", needle in goal_store)
    check("store goal source: 403 permissionDenied downgrades to read-only like send/stop/queue, still throws real error",
          'if mapped.kind == .permissionDenied {' in goal_store
          and 'downgradeToReadOnly()' in goal_store
          and 'throw mapped' in goal_store)
    action_start = goal_store.index('private func performRemoteGoalAction(')
    request_at = goal_store.index('let reply = try await client.goalAction(', action_start)
    pre_request = goal_store[action_start:request_at]
    check("store goal source: no optimistic goal mutation before response",
          not re.search(r'(?<![\\w.])goal\s*=(?!=)', pre_request)
          and 'goalProjection.goal =' not in pre_request
          and 'applyActionResponse(' not in pre_request)
    check("store goal source: response applied only after server reply; clear/complete -> nil",
          request_at < goal_store.index('applyActionResponse(', request_at)
          and 'case .cleared:' in goal_store and 'newGoal = nil' in goal_store
          and 'case .invalid:' in goal_store)

    check("lifecycle source: stopStreaming + cancel reset goal projection",
          'resetGoalProjection(reason: "stopStreaming")' in lifecycle
          and 'resetGoalProjection(reason: "cancel")' in lifecycle)

    # 能力位
    check("capability: canEditGoal default false + aiHubWritable true",
          'var canEditGoal: Bool = false' in backend and 'canEditGoal: true' in backend)
    writable = backend.split('static let aiHubWritable = AgentCapabilities(')[1]
    check("capability: aiHubWritable explicitly enables canEditGoal",
          'canEditGoal: true' in writable.split(')')[0])
    readonly = backend.split('static let aiHubReadOnly = AgentCapabilities()')[0]
    check("capability: localDSH/readonly untouched",
          'canEditGoal: false' not in readonly)

    # 协议仍声明 goal/todos + 四个动作
    for needle in ['var goal: SessionGoal? { get }',
                   'var todos: [SessionTodoItem] { get }',
                   'func pauseGoal() async throws',
                   'func resumeGoal() async throws',
                   'func editGoal(objective: String) async throws',
                   'func clearGoal() async throws']:
        check(f"protocol source: {needle}", needle in protocol_file)

    # UI 现有槽位（不改视觉、不造按钮）
    check("UI slots: ChatView uses store.goal/store.todos for GoalBar/TodoPanel",
          'if let goal = store.goal {' in chatview and 'GoalBarView(goal: goal' in chatview
          and 'if !store.todos.isEmpty {' in chatview and 'TodoPanelView(todos: store.todos)' in chatview)
    for needle in ['store.capabilities.canEditGoal',
                   'try await store.clearGoal()',
                   'try await store.pauseGoal()',
                   'try await store.resumeGoal()',
                   'try await store.editGoal(objective: draftObjective)',
                   'error.localizedDescription']:
        check(f"palette source: {needle}", needle in palette)
    check("GoalBar/TodoPanel stay pure view by real data (no fake state)",
          'let goal: SessionGoal' in gobar and 'let todos: [SessionTodoItem]' in todo
          and 'isRemote' not in gobar and 'isRemote' not in todo
          and 'TODO' not in gobar)

    # 测试源 / 行数上限
    check("project.yml: AIHubGoalRules in test sources + build version untouched by this task",
          '- path: HarnessMobile/AIHubGoalRules.swift' in project)
    for name in ("AIHubGoalRules.swift", "RemoteConversationStore+Goal.swift",
                 "AIHubDirectClient+Goal.swift", "RemoteConversationStore+SSE.swift",
                 "RemoteConversationStore+ModelsPermissions.swift", "RemoteConversationStore.swift"):
        lines = sum(1 for _ in open(APP / name, encoding="utf-8"))
        check(f"line limit <=1200: {name} ({lines})", lines <= 1200)
    test_file = TESTS / "AIHubGoalRulesTests.swift"
    test_lines = sum(1 for _ in open(test_file, encoding="utf-8"))
    check(f"line limit <=1200: AIHubGoalRulesTests.swift ({test_lines})", test_lines <= 1200)
    tests_src = test_file.read_text(encoding="utf-8")
    for needle in ['func testParseGoalNestedProjectionShape', 'func testParseTodosFiltersInvalidItemsAndHandlesNull',
                   'func testStreamFrameDropsStaleSeqAndAllowsEqualSeqIdempotently',
                   'func testSwitchingSessionResetsOldProjection',
                   'func testStatsBaselineDiscardedWhenStreamAdvancedDuringRequest',
                   'func testSwitchingSessionReportsClearedGoalAndTodosForPublishedSync',
                   'func testParseActionGoalResponseNormalizesGoalViewClearAndComplete',
                   'func testActionResponseIgnoredWhenStreamFrameArrivedDuringAction',
                   'func testActionResponseClearSetsNilAndInFlightTokenGuards',
                   'func testActionBodyValidationRejectsBadInput',
                   'func testFailureKindByErrorCode',
                   'func testCursorAdvancingSeqExcludesSessionProjection']:
        check(f"tests source: {needle}", needle in tests_src)


# ---------------------------------------------------------------------------
# 插件契约（本机存在时校验；CI 无插件目录时跳过，不算失败）
# ---------------------------------------------------------------------------


def run_plugin_contract_if_present():
    plugin = Path(r"C:\Users\Administrator\.dsh\profiles\desktop\node_modules\dsh-mobile-plugin\lib\mobile")
    session_goal = plugin / "session-goal.js"
    permissions = plugin / "permissions.js"
    if not session_goal.exists() or not permissions.exists():
        print("SKIP plugin contract (plugin not installed on this machine)")
        return
    sg = session_goal.read_text(encoding="utf-8")
    perm = permissions.read_text(encoding="utf-8")
    check("plugin contract: actions pause/resume/clear/edit only (no complete)",
          "new Set(['pause', 'resume', 'clear'])" in sg and "action === 'edit'" in sg
          and 'action === \'complete\'' not in sg and "'complete'" not in sg)
    check("plugin contract: session/goal listed under INPUT permission",
          "'/api/mobile/v1/session/goal': V.INPUT" in perm)
    check("plugin contract: edit requires non-empty objective, ref required",
          "typeof objective !== 'string' || !objective.trim()" in sg
          and "!action || !sessionId || !ref || typeof ref !== 'object'" in sg)


def main():
    run_scenarios()
    run_source_invariants()
    run_plugin_contract_if_present()
    print(f"--- {checks} checks, {len(failures)} failures ---")
    if failures:
        for failure in failures:
            print(f"FAILED: {failure}")
        raise SystemExit(1)
    print("ALL GOAL PROJECTION REPLAY CHECKS PASSED")


if __name__ == "__main__":
    main()
