import Foundation
// XCTest 不在 check.py import 白名单内；@preconcurrency import 为合法 Swift 写法。
@preconcurrency import XCTest

/// build 133 远程排队条：`session/queue` items 解析、placement 分流、clientMessageId 对账、`queue/update` 动作体。
/// 纯 Foundation，不依赖 UI/URLSession。
final class AIHubQueueRulesTests: XCTestCase {

    // MARK: - fixtures

    private func textBlock(_ text: String) -> JSONObject { ["type": "text", "text": text] }
    private func imageBlock() -> JSONObject { ["type": "image", "mediaType": "image/jpeg"] }

    private func frameItem(id: String,
                           placement: String,
                           content: Any,
                           rpcId: String? = nil,
                           clientMessageId: String? = nil,
                           messageClientMessageId: String? = nil) -> JSONObject {
        var source: JSONObject = ["kind": "user"]
        if let rpcId { source["rpcId"] = rpcId }
        if let clientMessageId { source["clientMessageId"] = clientMessageId }
        var message: JSONObject = ["id": "host-\(id)", "content": content, "source": source]
        if let messageClientMessageId { message["clientMessageId"] = messageClientMessageId }
        return ["id": id, "placement": placement, "message": message]
    }

    private func queuedItem(id: String, text: String, cid: String?) -> AIHubQueuedMessage {
        AIHubQueuedMessage(id: id, text: text, placement: .queued,
                           clientMessageID: cid, imageCount: 0, hasOtherBlocks: false)
    }

    // MARK: - parseItems：真实帧字段形状

    func testParseQueuedItemUsesResponseRpcIdAsClientMessageId() {
        let rows: [Any] = [
            frameItem(id: "q1",
                      placement: "queued",
                      content: [textBlock("第一行"), textBlock("第二行")],
                      rpcId: "mobile:client-1"),
        ]
        let items = AIHubQueueRules.parseItems(rows)
        XCTAssertEqual(items.count, 1)
        let item = items[0]
        XCTAssertEqual(item.id, "q1")
        XCTAssertEqual(item.placement, .queued)
        XCTAssertTrue(item.isQueued)
        XCTAssertEqual(item.text, "第一行\n第二行")
        XCTAssertEqual(item.clientMessageID, "client-1")
        XCTAssertEqual(item.previewText, "第一行\n第二行")
        XCTAssertTrue(item.canEditText)
    }

    func testParseSteeringUsesExplicitClientMessageIds() {
        let rows: [Any] = [
            frameItem(id: "s1", placement: "steering", content: [textBlock("插话")],
                      clientMessageId: "cid-source", messageClientMessageId: "cid-message"),
            frameItem(id: "s2", placement: "steering", content: [textBlock("插话2")],
                      clientMessageId: "cid-source-2"),
        ]
        let items = AIHubQueueRules.parseItems(rows)
        XCTAssertEqual(items.map(\.placement), [.steering, .steering])
        XCTAssertEqual(items.map(\.clientMessageID), ["cid-message", "cid-source-2"])
        XCTAssertFalse(items[0].isQueued)
    }

    func testParseImageContentIsNotEditableAndHasRealPreview() {
        let rows: [Any] = [
            frameItem(id: "img-only", placement: "queued", content: [imageBlock()]),
            frameItem(id: "img-text", placement: "queued", content: [imageBlock(), textBlock("看图")]),
            frameItem(id: "other", placement: "queued", content: [["type": "file", "name": "a.pdf"] as JSONObject]),
            frameItem(id: "malformed-block", placement: "queued",
                      content: ["junk", 42, textBlock("保留")] as [Any]),
        ]
        let items = AIHubQueueRules.parseItems(rows)
        XCTAssertEqual(items.count, 4)
        XCTAssertEqual(items[0].text, "")
        XCTAssertEqual(items[0].imageCount, 1)
        XCTAssertEqual(items[0].previewText, "图片 ×1")
        XCTAssertFalse(items[0].canEditText)
        XCTAssertEqual(items[1].text, "看图")
        XCTAssertEqual(items[1].imageCount, 1)
        XCTAssertFalse(items[1].canEditText)
        XCTAssertEqual(items[2].imageCount, 0)
        XCTAssertTrue(items[2].hasOtherBlocks)
        XCTAssertEqual(items[2].previewText, "附件消息")
        XCTAssertFalse(items[2].canEditText)
        XCTAssertEqual(items[3].text, "保留")
        XCTAssertFalse(items[3].hasOtherBlocks)
        XCTAssertTrue(items[3].canEditText)
    }

    func testParseStringContentAndPhotoCaptionLines() {
        let rows: [Any] = [
            frameItem(id: "plain", placement: "queued", content: "纯字符串正文"),
            frameItem(id: "caption", placement: "queued",
                      content: [textBlock("\u{2063}[照片 1]\n真实正文\n\u{2063}[照片 2]"), imageBlock()]),
        ]
        let items = AIHubQueueRules.parseItems(rows)
        XCTAssertEqual(items.map(\.text), ["纯字符串正文", "真实正文"])
    }

    func testParseSkipsMalformedRowsWithoutInventingItems() {
        let rows: [Any] = [
            "not a dict",
            ["placement": "queued", "message": ["id": "m", "content": [textBlock("缺 id")]]],
            ["id": "no-placement", "message": ["id": "m", "content": [textBlock("缺 placement")]]],
            ["id": "unknown-placement", "placement": "later", "message": ["id": "m", "content": [textBlock("未知状态")]]],
            ["id": "no-message", "placement": "queued"],
            ["id": "bad-message", "placement": "queued", "message": "oops"],
            ["id": "   ", "placement": "queued", "message": ["id": "m", "content": [textBlock("空 id")]]],
            frameItem(id: "ok", placement: "queued", content: [textBlock("保留")], rpcId: "mobile:"),
        ]
        let items = AIHubQueueRules.parseItems(rows)
        XCTAssertEqual(items.map(\.id), ["ok"])
        XCTAssertNil(items[0].clientMessageID)
        XCTAssertEqual(AIHubQueueRules.parseItems(nil).count, 0)
        XCTAssertEqual(AIHubQueueRules.parseItems("oops").count, 0)
        XCTAssertEqual(AIHubQueueRules.parseItems([String: Any]()).count, 0)
    }

    // MARK: - normalizedClientMessageID

    func testNormalizedClientMessageID() {
        XCTAssertEqual(AIHubQueueRules.normalizedClientMessageID("mobile:abc"), "abc")
        XCTAssertEqual(AIHubQueueRules.normalizedClientMessageID("  mobile: abc  "), "abc")
        XCTAssertEqual(AIHubQueueRules.normalizedClientMessageID("abc"), "abc")
        XCTAssertNil(AIHubQueueRules.normalizedClientMessageID("mobile:"))
        XCTAssertNil(AIHubQueueRules.normalizedClientMessageID("   "))
        XCTAssertNil(AIHubQueueRules.normalizedClientMessageID(nil))
    }

    // MARK: - reconcile：queued 才进排队条、只有 queued 消费本地乐观项

    func testReconcileOnlyQueuedConsumesLocalPendingAndKeepsSteeringOut() {
        let items = [
            queuedItem(id: "q1", text: "一", cid: "local-1"),
            AIHubQueuedMessage(id: "s1", text: "插话", placement: .steering,
                               clientMessageID: "local-2", imageCount: 0, hasOtherBlocks: false),
            queuedItem(id: "q3", text: "三", cid: "local-3"),
            queuedItem(id: "q4", text: "外部排队", cid: nil),
        ]
        let result = AIHubQueueRules.reconcile(items: items, localPendingIDs: ["local-1", "local-2", "local-3", "local-x"])
        XCTAssertEqual(result.queued.map(\.id), ["q1", "q3", "q4"])
        XCTAssertEqual(result.steering.map(\.id), ["s1"])
        // steering 只回执：不消费本地 steer 乐观项（等 user/message 回声）；无 cid 的队列项不按文本猜测。
        XCTAssertEqual(result.consumedLocalIDs, ["local-1", "local-3"])
        XCTAssertEqual(AIHubQueueRules.localPendingIDsToKeep(localPendingIDs: ["local-1", "local-2", "local-3", "local-x"],
                                                            consumedLocalIDs: result.consumedLocalIDs),
                       ["local-2", "local-x"])
    }

    func testReconcileKeepsHostOrderAndDropsDuplicateItemIDs() {
        let items = [
            queuedItem(id: "q2", text: "先到", cid: "c2"),
            queuedItem(id: "q1", text: "后到", cid: "c1"),
            queuedItem(id: "q2", text: "重复 id", cid: "c9"),
        ]
        let result = AIHubQueueRules.reconcile(items: items, localPendingIDs: ["c1", "c2", "c9"])
        XCTAssertEqual(result.queued.map(\.id), ["q2", "q1"])
        XCTAssertEqual(result.queued.first?.text, "先到")
        XCTAssertEqual(result.consumedLocalIDs, ["c1", "c2"])
    }

    func testReconcileEmptyFrameClearsQueueButDoesNotConsumeLocal() {
        let result = AIHubQueueRules.reconcile(items: [], localPendingIDs: ["local-1"])
        XCTAssertTrue(result.queued.isEmpty)
        XCTAssertTrue(result.steering.isEmpty)
        XCTAssertTrue(result.consumedLocalIDs.isEmpty)
        XCTAssertEqual(AIHubQueueRules.localPendingIDsToKeep(localPendingIDs: ["local-1"],
                                                            consumedLocalIDs: result.consumedLocalIDs),
                       ["local-1"])
    }

    func testReconcileParsedFrameEndToEnd() {
        let rows: [Any] = [
            frameItem(id: "q1", placement: "queued", content: [textBlock("手机排的")], rpcId: "mobile:cid-a"),
            frameItem(id: "s1", placement: "steering", content: [textBlock("插话")], rpcId: "mobile:cid-b"),
            frameItem(id: "q2", placement: "queued", content: [textBlock("电脑端排的")]),
        ]
        let items = AIHubQueueRules.parseItems(rows)
        let result = AIHubQueueRules.reconcile(items: items, localPendingIDs: ["cid-a", "cid-b"])
        XCTAssertEqual(result.queued.map(\.id), ["q1", "q2"])
        XCTAssertEqual(result.queued.map(\.text), ["手机排的", "电脑端排的"])
        XCTAssertEqual(result.steering.map(\.id), ["s1"])
        XCTAssertEqual(result.consumedLocalIDs, ["cid-a"])
    }

    // MARK: - queue/update 动作体与可发起性

    func testEditActionBodyMatchesHostContract() {
        let body = AIHubQueueUpdateAction.edit(text: "改后的正文").body
        XCTAssertEqual(body["kind"] as? String, "edit")
        let content = body["content"] as? [JSONObject]
        XCTAssertEqual(content?.count, 1)
        XCTAssertEqual(content?.first?["type"] as? String, "text")
        XCTAssertEqual(content?.first?["text"] as? String, "改后的正文")
        XCTAssertEqual(AIHubQueueUpdateAction.edit(text: "x").displayName, "编辑排队消息")
    }

    func testRemoveAndSteerActionBodiesMatchHostContract() {
        let remove = AIHubQueueUpdateAction.remove.body
        XCTAssertEqual(remove["kind"] as? String, "remove")
        XCTAssertNil(remove["content"])
        XCTAssertEqual(AIHubQueueUpdateAction.remove.displayName, "撤回排队消息")

        let steer = AIHubQueueUpdateAction.steer.body
        XCTAssertEqual(steer["kind"] as? String, "steer")
        XCTAssertNil(steer["content"])
        XCTAssertEqual(AIHubQueueUpdateAction.steer.displayName, "提前插话")
    }

    func testActionAllowedMatrix() {
        let textOnly = queuedItem(id: "q1", text: "文本", cid: nil)
        let withImage = AIHubQueuedMessage(id: "q2", text: "图", placement: .queued,
                                           clientMessageID: nil, imageCount: 1, hasOtherBlocks: false)
        let steering = AIHubQueuedMessage(id: "s1", text: "插话", placement: .steering,
                                          clientMessageID: nil, imageCount: 0, hasOtherBlocks: false)
        XCTAssertTrue(AIHubQueueUpdateAction.edit(text: "新").isAllowed(for: textOnly))
        XCTAssertFalse(AIHubQueueUpdateAction.edit(text: "新").isAllowed(for: withImage))
        XCTAssertTrue(AIHubQueueUpdateAction.remove.isAllowed(for: textOnly))
        XCTAssertTrue(AIHubQueueUpdateAction.remove.isAllowed(for: withImage))
        XCTAssertTrue(AIHubQueueUpdateAction.remove.isAllowed(for: steering))
        XCTAssertTrue(AIHubQueueUpdateAction.steer.isAllowed(for: textOnly))
        XCTAssertFalse(AIHubQueueUpdateAction.steer.isAllowed(for: steering))
    }

    func testQueuedMessageEqualityAndIdentity() {
        let a = queuedItem(id: "q1", text: "同", cid: "c")
        let b = queuedItem(id: "q1", text: "同", cid: "c")
        let c = queuedItem(id: "q2", text: "同", cid: "c")
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
        XCTAssertEqual([a, b, c].map(\.id), ["q1", "q1", "q2"])
    }
}
