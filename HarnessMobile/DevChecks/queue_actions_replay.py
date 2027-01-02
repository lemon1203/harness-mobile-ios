#!/usr/bin/env python3
"""build 133 远程排队条动作回放：`session/queue` 解析/对账/动作体 + Swift 接线源码不变量。

纯逻辑镜像 `HarnessMobile/AIHubQueueRules.swift`（与 `AIHubQueueRulesTests.swift` 同口径）：
- 插件 `queueItems` 形状 `{ id, placement, message: { id, content, source?, clientMessageId? } }`；
- 仅 `placement == "queued"` 进排队条并消费本地 optimistic pending；`steering` 仅回执；
- `queue/update` 动作体 edit/remove/steer。

另外检查 Swift/文档接线（路径、能力位、错误码、门控、文档版本）——不编译 Swift，仅源码级。
"""

from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "HarnessMobile"
DOCS = ROOT / "docs"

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
# 纯逻辑镜像（对齐 AIHubQueueRules.swift）
# ---------------------------------------------------------------------------

MOBILE_PREFIX = "mobile:"
PHOTO_SENTINEL = "\u2063"


def normalize_cid(raw):
    if not isinstance(raw, str):
        return None
    value = raw.strip()
    if not value:
        return None
    if value.startswith(MOBILE_PREFIX):
        value = value[len(MOBILE_PREFIX):].strip()
    return value or None


def strip_photo_caption_lines(text):
    if PHOTO_SENTINEL not in text:
        return text
    lines = [line for line in text.split("\n") if not line.startswith(PHOTO_SENTINEL)]
    return "\n".join(lines).strip("\n")


def parse_content(raw):
    if isinstance(raw, str):
        return {"text": strip_photo_caption_lines(raw), "images": 0, "other": False}
    if not isinstance(raw, list):
        return {"text": "", "images": 0, "other": False}
    texts, images, other = [], 0, False
    for block in raw:
        if not isinstance(block, dict):
            # 与 Swift `for case let block as JSONObject` 一致：非对象块静默跳过（插件真实形状）。
            continue
        kind = block.get("type", "")
        if kind == "text":
            if isinstance(block.get("text"), str):
                texts.append(block["text"])
        elif kind == "image":
            images += 1
        else:
            other = True
    return {"text": strip_photo_caption_lines("\n".join(texts)), "images": images, "other": other}


def cid_of(message, source):
    for raw in (message.get("clientMessageId"), (source or {}).get("clientMessageId")):
        cid = normalize_cid(raw)
        if cid:
            return cid
    for raw in ((source or {}).get("rpcId"), message.get("rpcId")):
        if isinstance(raw, str) and raw.startswith(MOBILE_PREFIX):
            return normalize_cid(raw)
    return None


def parse_items(raw):
    if not isinstance(raw, list):
        return []
    result = []
    for row in raw:
        if not isinstance(row, dict):
            continue
        item_id = row.get("id")
        placement_raw = row.get("placement")
        message = row.get("message")
        if not isinstance(item_id, str) or not item_id.strip():
            continue
        if not isinstance(placement_raw, str) or placement_raw.strip() not in ("queued", "steering"):
            continue
        if not isinstance(message, dict):
            continue
        content = parse_content(message.get("content"))
        source = message.get("source") if isinstance(message.get("source"), dict) else None
        result.append({
            "id": item_id.strip(),
            "placement": placement_raw.strip(),
            "text": content["text"],
            "clientMessageID": cid_of(message, source),
            "imageCount": content["images"],
            "hasOtherBlocks": content["other"],
        })
    return result


def preview_text(item):
    if item["text"]:
        return item["text"]
    if item["imageCount"] > 0:
        return f"图片 ×{item['imageCount']}"
    return "附件消息" if item["hasOtherBlocks"] else "消息"


def can_edit_text(item):
    return item["imageCount"] == 0 and not item["hasOtherBlocks"]


def action_body(action):
    if action[0] == "edit":
        return {"kind": "edit", "content": [{"type": "text", "text": action[1]}]}
    return {"kind": action[0]}


def action_allowed(action, item):
    if action[0] == "edit":
        return can_edit_text(item)
    if action[0] == "steer":
        return item["placement"] == "queued"
    return True


def reconcile(items, local_pending_ids):
    queued, steering, seen = [], [], set()
    queued_cids = set()
    for item in items:
        if item["placement"] == "queued":
            if item["id"] in seen:
                continue
            seen.add(item["id"])
            queued.append(item)
            if item["clientMessageID"]:
                queued_cids.add(item["clientMessageID"])
        else:
            steering.append(item)
    consumed = {cid for cid in local_pending_ids if cid in queued_cids}
    return {"queued": queued, "steering": steering, "consumedLocalIDs": consumed}


# ---------------------------------------------------------------------------
# 回放场景
# ---------------------------------------------------------------------------


def run_scenarios():
    # 1) 真实帧形状：queued + source.rpcId mobile:<cid>
    rows = [{
        "id": "q1", "placement": "queued",
        "message": {
            "id": "host-q1",
            "content": [{"type": "text", "text": "第一行"}, {"type": "text", "text": "第二行"}],
            "source": {"kind": "user", "rpcId": "mobile:cid-1"},
        },
    }]
    items = parse_items(rows)
    check("parse queued item: id/text/placement/cid", len(items) == 1
          and items[0]["id"] == "q1" and items[0]["placement"] == "queued"
          and items[0]["text"] == "第一行\n第二行"
          and items[0]["clientMessageID"] == "cid-1" and can_edit_text(items[0]))

    # 2) steering + 显式 clientMessageId（message 优先于 source）
    rows = [
        {"id": "s1", "placement": "steering",
         "message": {"id": "m", "content": [{"type": "text", "text": "插话"}],
                     "source": {"clientMessageId": "cid-source"},
                     "clientMessageId": "cid-message"}},
        {"id": "s2", "placement": "steering",
         "message": {"id": "m2", "content": [{"type": "text", "text": "插话2"}],
                     "source": {"clientMessageId": "cid-source2"}}},
    ]
    items = parse_items(rows)
    check("parse steering placements/clientMessageIds",
          [i["placement"] for i in items] == ["steering", "steering"]
          and [i["clientMessageID"] for i in items] == ["cid-message", "cid-source2"])

    # 3) 图片/其他块：不可编辑、预览真实
    rows = [
        {"id": "img-only", "placement": "queued",
         "message": {"id": "m", "content": [{"type": "image", "mediaType": "image/jpeg"}]}},
        {"id": "img-text", "placement": "queued",
         "message": {"id": "m", "content": [{"type": "image"}, {"type": "text", "text": "看图"}]}},
        {"id": "other", "placement": "queued",
         "message": {"id": "m", "content": [{"type": "file", "name": "a.pdf"}]}},
    ]
    items = parse_items(rows)
    check("image/other blocks not editable + honest preview",
          len(items) == 3 and items[0]["text"] == "" and items[0]["imageCount"] == 1
          and preview_text(items[0]) == "图片 ×1" and not can_edit_text(items[0])
          and items[1]["text"] == "看图" and not can_edit_text(items[1])
          and items[2]["hasOtherBlocks"] and preview_text(items[2]) == "附件消息"
          and not can_edit_text(items[2]))

    # 4) 字符串 content + 照片说明哨兵行剥离
    rows = [
        {"id": "plain", "placement": "queued", "message": {"id": "m", "content": "纯字符串正文"}},
        {"id": "caption", "placement": "queued",
         "message": {"id": "m", "content": [
             {"type": "text", "text": f"{PHOTO_SENTINEL}[照片 1]\n真实正文\n{PHOTO_SENTINEL}[照片 2]"},
             {"type": "image"}]}},
    ]
    items = parse_items(rows)
    check("string content + photo caption lines", [i["text"] for i in items] == ["纯字符串正文", "真实正文"])

    # 4b) 非对象 block（malformed）按 Swift 语义跳过，不当作图片/其他块、不影响可编辑性
    rows = [
        {"id": "malformed-block", "placement": "queued",
         "message": {"id": "m", "content": ["junk", 42, None,
                                             {"type": "text", "text": "保留"}]}},
    ]
    items = parse_items(rows)
    check("malformed non-object blocks skipped (Swift JSONObject cast parity)",
          len(items) == 1 and items[0]["text"] == "保留" and items[0]["imageCount"] == 0
          and not items[0]["hasOtherBlocks"] and items[0]["clientMessageID"] is None)

    # 5) 坏行/未知 placement/空 id/非数组：跳过不编造
    rows = [
        "not a dict",
        {"placement": "queued", "message": {"id": "m", "content": [{"type": "text", "text": "缺 id"}]}},
        {"id": "no-placement", "message": {"id": "m", "content": [{"type": "text", "text": "缺 placement"}]}},
        {"id": "unknown", "placement": "later", "message": {"id": "m", "content": [{"type": "text", "text": "未知"}]}},
        {"id": "no-message", "placement": "queued"},
        {"id": "bad-message", "placement": "queued", "message": "oops"},
        {"id": "   ", "placement": "queued", "message": {"id": "m", "content": [{"type": "text", "text": "空 id"}]}},
        {"id": "ok", "placement": "queued",
         "message": {"id": "m", "content": [{"type": "text", "text": "保留"}],
                     "source": {"rpcId": "mobile:"}}},
    ]
    items = parse_items(rows)
    check("malformed rows skipped without inventing items",
          [i["id"] for i in items] == ["ok"] and items[0]["clientMessageID"] is None
          and parse_items(None) == [] and parse_items("oops") == [] and parse_items({}) == [])

    # 6) normalize_cid
    check("normalizedClientMessageID",
          normalize_cid("mobile:abc") == "abc" and normalize_cid("  mobile: abc  ") == "abc"
          and normalize_cid("abc") == "abc" and normalize_cid("mobile:") is None
          and normalize_cid("   ") is None and normalize_cid(None) is None)

    # 7) 仅 queued 消费本地乐观项；steering 不消费
    def mkq(i, text, cid, placement="queued"):
        return {"id": i, "placement": placement, "text": text, "clientMessageID": cid,
                "imageCount": 0, "hasOtherBlocks": False}

    items = [mkq("q1", "一", "local-1"), mkq("s1", "插话", "local-2", "steering"),
             mkq("q3", "三", "local-3"), mkq("q4", "外部排队", None)]
    rec = reconcile(items, ["local-1", "local-2", "local-3", "local-x"])
    check("reconcile: only queued consumes local pending; steering kept out",
          [i["id"] for i in rec["queued"]] == ["q1", "q3", "q4"]
          and [i["id"] for i in rec["steering"]] == ["s1"]
          and rec["consumedLocalIDs"] == {"local-1", "local-3"})

    # 8) 宿主保序 + 重复 item id 去重
    items = [mkq("q2", "先到", "c2"), mkq("q1", "后到", "c1"), mkq("q2", "重复 id", "c9")]
    rec = reconcile(items, ["c1", "c2", "c9"])
    check("reconcile: host order + duplicate id dedupe",
          [i["id"] for i in rec["queued"]] == ["q2", "q1"]
          and rec["queued"][0]["text"] == "先到"
          and rec["consumedLocalIDs"] == {"c1", "c2"})

    # 9) 空帧清队列但不消费本地项
    rec = reconcile([], ["local-1"])
    check("reconcile: empty frame clears queue without consuming local",
          rec["queued"] == [] and rec["steering"] == [] and rec["consumedLocalIDs"] == set())

    # 10) 解析 + 对账端到端
    rows = [
        {"id": "q1", "placement": "queued",
         "message": {"id": "m", "content": [{"type": "text", "text": "手机排的"}],
                     "source": {"rpcId": "mobile:cid-a"}}},
        {"id": "s1", "placement": "steering",
         "message": {"id": "m", "content": [{"type": "text", "text": "插话"}],
                     "source": {"rpcId": "mobile:cid-b"}}},
        {"id": "q2", "placement": "queued",
         "message": {"id": "m", "content": [{"type": "text", "text": "电脑端排的"}]}},
    ]
    rec = reconcile(parse_items(rows), ["cid-a", "cid-b"])
    check("parse + reconcile end-to-end",
          [i["id"] for i in rec["queued"]] == ["q1", "q2"]
          and [i["text"] for i in rec["queued"]] == ["手机排的", "电脑端排的"]
          and [i["id"] for i in rec["steering"]] == ["s1"]
          and rec["consumedLocalIDs"] == {"cid-a"})

    # 11) 动作体（与宿主 updateQueue 契约逐字）
    body = action_body(("edit", "改后的正文"))
    check("edit action body", body == {"kind": "edit",
                                       "content": [{"type": "text", "text": "改后的正文"}]})
    check("remove action body", action_body(("remove",)) == {"kind": "remove"})
    check("steer action body", action_body(("steer",)) == {"kind": "steer"})

    # 12) 可发起矩阵
    text_only = mkq("q1", "文本", None)
    with_image = {"id": "q2", "placement": "queued", "text": "图", "clientMessageID": None,
                  "imageCount": 1, "hasOtherBlocks": False}
    steering = mkq("s1", "插话", None, "steering")
    check("action allowed matrix",
          action_allowed(("edit", "新"), text_only)
          and not action_allowed(("edit", "新"), with_image)
          and action_allowed(("remove",), text_only) and action_allowed(("remove",), with_image)
          and action_allowed(("remove",), steering)
          and action_allowed(("steer",), text_only) and not action_allowed(("steer",), steering))


# ---------------------------------------------------------------------------
# Swift / 文档源码不变量
# ---------------------------------------------------------------------------


def run_source_invariants():
    rules = read("HarnessMobile/AIHubQueueRules.swift")
    messaging = read("HarnessMobile/AIHubDirectClient+Messaging.swift")
    sse = read("HarnessMobile/RemoteConversationStore+SSE.swift")
    senddraft = read("HarnessMobile/RemoteConversationStore+SendDraft.swift")
    store = read("HarnessMobile/RemoteConversationStore.swift")
    protocol_file = read("HarnessMobile/ConversationStoreProtocol.swift")
    backend = read("HarnessMobile/AgentBackend.swift")
    composer = read("HarnessMobile/ChatView+Composer.swift")
    chatview = read("HarnessMobile/ChatView.swift")
    strip = read("HarnessMobile/HMBusyQueueStrip.swift")
    lifecycle = read("HarnessMobile/RemoteConversationStore+Lifecycle.swift")
    project = read("project.yml")
    audit = read("docs/ui-unification-audit.md")
    xctest = read("docs/xctest-plan.md")
    readme = read("README.md")
    sourcemap = read("docs/source-map.md")

    # AIHubDirectClient.queueUpdate
    for needle in ['func queueUpdate(sessionId: String,',
                   'itemId: String,',
                   'action: AIHubQueueUpdateAction',
                   'path: "session/queue/update"',
                   '"itemId": iid',
                   '"action": action.body']:
        check(f"client source: {needle}", needle in messaging)

    # 队列帧接入 / 对账 / 错误处理
    for needle in ['case "session/queue":',
                   'applyBusyQueueFrame(payload["items"])',
                   'AIHubQueueRules.parseItems(rawItems)',
                   'AIHubQueueRules.reconcile(items: items, localPendingIDs: localIDs)',
                   'queuedBusyItems = reconciled.queued',
                   'pendingBusySends.removeAll { consumed.contains($0.id) }',
                   'busySendBaselineSeq.removeValue(forKey: id)',
                   'busyQueueActionToken = nil',
                   'busyQueueActionItemID = nil',
                   'queuedBusyItems = []',
                   'func editQueuedBusyItem(id: String, text: String) async -> Bool',
                   'func removeQueuedBusyItem(id: String) async -> Bool',
                   'func steerQueuedBusyItem(id: String) async -> Bool',
                   'guard isSending else',
                   'session/queue-item-not-found',
                   'session/steer-unavailable',
                   'session/attachment-invalid',
                   'queueUpdate(sessionId: sid, itemId: itemID, action: action)',
                   'recordSteerInterruptBaseline()',
                   'isQueueFeedReady = true',
                   '&& isQueueFeedReady',
                   'if status >= 500 || status == 408',
                   '结果尚未确认（\\(errorMessage(of: error))）；请以最新队列状态为准。',
                   'clearBusyQueueActionError()']:
        check(f"store source: {needle}", needle in sse)
    check("store source: no Int.max steer baseline residue",
          'currentTurn ?? Int.max' not in sse and 'currentTurn ?? Int.max' not in senddraft
          and 'steerInterruptBaselineTurn = max(' not in sse)
    check("SSE steer delegates to shared recordSteerInterruptBaseline helper (inline duplicate removed)",
          'recordSteerInterruptBaseline()' in sse
          and 'steerInterruptBaselineTurn = max(' not in sse)

    check("store source: pendingBusySends stays local-only (no queued items injected into it)",
          'pendingBusySends.append' not in sse and 'queuedBusyItems' in store)
    check("send draft source: acceptBusySend skips local append when queue frame already has cid",
          'queuedBusyItems.contains { $0.clientMessageID == pending.id }' in senddraft)
    check("send draft source: direct busy steer + queue steer share if-let baseline helper",
          'func recordSteerInterruptBaseline()' in senddraft
          and 'guard let currentTurn else { return }' in senddraft
          and 'if context.mode == .steer { recordSteerInterruptBaseline() }' in senddraft)
    check("lifecycle source: stopStreaming clears queue readiness/action token/items; cancel clears items",
          'func stopStreaming() {' in lifecycle
          and lifecycle.index('func stopStreaming() {') < lifecycle.index('isQueueFeedReady = false', lifecycle.index('func stopStreaming() {'))
          and lifecycle.index('queuedBusyItems = []', lifecycle.index('func stopStreaming() {')) < lifecycle.index('func cancel() {', lifecycle.index('func stopStreaming() {'))
          and 'queuedBusyItems = []' in lifecycle[lifecycle.index('func cancel() {'):])
    check("store source: queuedBusyItems / action state published",
          '@Published internal(set) var queuedBusyItems: [AIHubQueuedMessage]' in store
          and '@Published internal(set) var busyQueueActionItemID: String?' in store
          and '@Published internal(set) var isQueueFeedReady = false' in store
          and 'internal var busyQueueActionToken: UUID?' in store)

    # 能力位
    check("capability source: flags default false + aiHubWritable true",
          'var supportsBusyQueueCancel: Bool = false' in backend
          and 'var supportsBusyQueueEdit: Bool = false' in backend
          and 'supportsBusyQueueCancel: true' in backend
          and 'supportsBusyQueueEdit: true' in backend)
    local_block = backend.split('static let localDSH = AgentCapabilities(')[1].split('static let aiHubReadOnly')[0]
    check("capability source: localDSH does not claim remote queue actions",
          'supportsBusyQueue' not in local_block)

    # 协议 + 默认
    for needle in ['var queuedBusyItems: [AIHubQueuedMessage] { get }',
                   'var busyQueueActionItemID: String? { get }',
                   'var busyQueueActionsAvailable: Bool { get }',
                   'func editQueuedBusyItem(id: String, text: String) async -> Bool',
                   'func removeQueuedBusyItem(id: String) async -> Bool',
                   'func steerQueuedBusyItem(id: String) async -> Bool',
                   'var queuedBusyItems: [AIHubQueuedMessage] { [] }',
                   'var busyQueueActionsAvailable: Bool { false }']:
        check(f"protocol source: {needle}", needle in protocol_file)

    # UI 门控 / 共用槽位 / 真实反馈
    for needle in ['HMBusyQueueStrip(store: store, localItems: pendingForCurrentSession)',
                   'store.capabilities.supportsBusySend',
                   '!pendingForCurrentSession.isEmpty || !store.queuedBusyItems.isEmpty']:
        check(f"composer source: {needle}", needle in composer)
    check("chatview source: bottomColumn gate uses showsPendingBusyStrip only",
          chatview.count('if showsPendingBusyStrip {') == 1
          and 'if !pendingForCurrentSession.isEmpty {' not in chatview)
    for needle in ['store.capabilities.supportsBusyQueueEdit && store.busyQueueActionsAvailable',
                   'store.capabilities.supportsBusyQueueCancel && store.busyQueueActionsAvailable',
                   'store.capabilities.supportsBusyQueueEdit',
                   'store.capabilities.supportsBusyQueueCancel',
                   'canEditActions && store.isSending',
                   'canEditActions && item.canEditText',
                   'store.editQueuedBusyItem(id: itemID, text: text)',
                   'store.removeQueuedBusyItem(id: item.id)',
                   'store.steerQueuedBusyItem(id: item.id)',
                   'HMColor.field',
                   'RoundedRectangle(cornerRadius: 10',
                   '正在处理排队消息操作',
                   '编辑排队消息']:
        check(f"strip source: {needle}", needle in strip)
    check("strip source: no isRemote branching / no fake host itemId",
          'isRemote' not in strip and 'queueOrigin' not in strip)
    check("strip source: edit button disabled when another row is being edited",
          'disabled: anyActionInFlight || editingItemID != nil' in strip)
    check("strip source: real progress + a11y contain when actions present",
          'store.busyQueueActionItemID == item.id' in strip
          and 'ProgressView()' in strip
          and 'HMBusyRowAccessibility(combined: !hasActions)' in strip
          and 'children: combined ? .combine : .contain' in strip)
    for name in ('ChatView+Composer.swift', 'HMBusyQueueStrip.swift', 'AIHubQueueRules.swift'):
        lines = sum(1 for _ in open(APP / name, encoding='utf-8'))
        check(f"line limit <=1200: {name} ({lines})", lines <= 1200)

    # project / docs
    check("project.yml current build 147 + AIHubQueueRules in test sources",
          'CURRENT_PROJECT_VERSION: "147"' in project
          and '- path: HarnessMobile/AIHubQueueRules.swift' in project)
    check("UI spec v1.15 header + build 133 queue action slot + capability table",
          '# UI 统一总审计与冻结规范 v1.15' in audit
          and 'v1.12 修订（2027-01-01，build 133）' in audit
          and 'build 133 已接 `session/queue/update kind=remove`' in audit
          and '| `supportsBusyQueueCancel` / `supportsBusyQueueEdit` | false（已定义，本机不显示） | ✅（build 133） | false |' in audit)
    check("docs: xctest-plan current 20 files/367 cases + AIHubQueueRules closure",
          '20 个测试文件（367 个用例）' in xctest
          and 'AIHubQueueRulesTests.swift` | 14' in xctest
          and 'AIHubQueueRules.swift` | 被测（build 133）' in xctest)
    check("docs: README build 147/146/145/144/143/142/141/133 sections + current 367/212/83,111/1186/130 counts",
          'build 147（' in readme and 'build 146（' in readme and 'build 145（' in readme
          and 'build 144（' in readme and 'build 143（' in readme
          and 'build 142（' in readme and 'build 141（' in readme and 'build 133（远程排队条动作' in readme
          and '20 文件 / 7,265 行 / 367 用例' in readme and '212 个 Swift 文件' in readme
          and '83,111' in readme and '1186 行 / 130 checks' in readme)
    check("docs: source-map lists new files + build 146 current counts",
          '`HMBusyQueueStrip.swift` | 278' in sourcemap and '`AIHubQueueRules.swift` | 216' in sourcemap
          and '`HarnessMobileTests/AIHubQueueRulesTests.swift` | 236' in sourcemap and '`RemoteConversationStore+LiveHistoryFlow.swift` | 292' in sourcemap
          and '`HMNativeTimelineHostViewController.swift` | 1199' in sourcemap and '`HMNativeTimelineTableController.swift` | 1199' in sourcemap
          and '`HMNativeOfficialFlowMapper.swift` | 608' in sourcemap and '`HMNativeRowChromeViews.swift` | 749' in sourcemap
          and '`HarnessMobile/DevChecks/native_timeline_replay.py` | **build 142 新增、build 143–146 扩充**原生时间线回放（1186 行，当前 **130 checks**）' in sourcemap)


def main():
    run_scenarios()
    run_source_invariants()
    print(f"--- {checks} checks, {len(failures)} failures ---")
    if failures:
        for failure in failures:
            print(f"FAILED: {failure}")
        raise SystemExit(1)
    print("ALL QUEUE ACTIONS REPLAY CHECKS PASSED")


if __name__ == "__main__":
    main()
