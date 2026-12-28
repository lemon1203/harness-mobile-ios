import Foundation

/// 远程只读历史的 JSON 取值助手。JSONSerialization 的数字统一桥接为 NSNumber，
/// 所有解析都容忍缺省/null/形状不符，避免单条未知行拖垮整页历史。
enum RemoteHistoryJSON {
    static func string(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    static func int(_ value: Any?) -> Int? {
        if let number = value as? NSNumber {
            let double = number.doubleValue
            guard double.isFinite else { return nil }
            return Int(double.rounded())
        }
        if let text = value as? String { return Int(text) }
        return nil
    }

    static func double(_ value: Any?) -> Double? {
        if let number = value as? NSNumber {
            let double = number.doubleValue
            return double.isFinite ? double : nil
        }
        if let text = value as? String { return Double(text) }
        return nil
    }

    static func bool(_ value: Any?) -> Bool? {
        if let number = value as? NSNumber { return number.boolValue }
        if let value = value as? Bool { return value }
        return nil
    }

    static func dict(_ value: Any?) -> JSONObject? {
        value as? JSONObject
    }

    static func array(_ value: Any?) -> [Any] {
        value as? [Any] ?? []
    }

    /// 工具参数/结果可能是字符串，也可能是结构化 JSON；只读展示统一转成可读文本。
    static func displayText(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return nil
    }
}

/// GET `/session` 返回的只读会话元数据。
struct RemoteSessionDetail: Equatable {
    let sessionId: String
    let title: String
    let cwd: String?
    /// GET /session 的当前模式 id（如 standard / ptc）；缺失或空串时头部状态行优雅降级。
    let agentPreset: String?
    let blank: Bool
    let lastSeq: Int?

    static func parse(_ reply: JSONObject) -> RemoteSessionDetail? {
        guard let raw = reply["session"] as? JSONObject else { return nil }
        let sessionId = RemoteHistoryJSON.string(raw["sessionId"]) ?? ""
        guard !sessionId.isEmpty else { return nil }
        return RemoteSessionDetail(
            sessionId: sessionId,
            title: RemoteHistoryJSON.string(raw["title"]) ?? "",
            cwd: RemoteHistoryJSON.string(raw["cwd"]),
            agentPreset: RemoteHistoryJSON.string(raw["agentPreset"]),
            blank: RemoteHistoryJSON.bool(raw["blank"]) ?? false,
            lastSeq: RemoteHistoryJSON.int(raw["lastSeq"])
        )
    }
}

struct RemoteHistoryImage: Equatable {
    let mediaType: String?
    let name: String?
    let width: Int?
    let height: Int?
    let bytes: Int?
    let mediaIds: [String]
    let attachmentId: String?
    let hasInlineData: Bool
    let inlineData: Data?
    let unavailable: Bool

    static func parse(_ raw: JSONObject, unavailable: Bool = false) -> RemoteHistoryImage {
        let mediaIds = RemoteHistoryJSON.array(raw["mediaIds"]).compactMap { RemoteHistoryJSON.string($0) }
        let inlineData = raw["data"]
        let hasInlineData: Bool
        if let data = inlineData as? String {
            hasInlineData = !data.isEmpty
        } else {
            hasInlineData = inlineData != nil && !(inlineData is NSNull)
        }
        let encoded = inlineData as? String ?? ""
        let parsedInlineData = encoded.isEmpty
            ? nil
            : Data(base64Encoded: encoded, options: [.ignoreUnknownCharacters])
        return RemoteHistoryImage(
            mediaType: RemoteHistoryJSON.string(raw["mediaType"]),
            name: RemoteHistoryJSON.string(raw["name"]),
            width: RemoteHistoryJSON.int(raw["width"]),
            height: RemoteHistoryJSON.int(raw["height"]),
            bytes: RemoteHistoryJSON.int(raw["bytes"]),
            mediaIds: mediaIds,
            attachmentId: RemoteHistoryJSON.string(raw["attachmentId"]),
            hasInlineData: hasInlineData,
            inlineData: parsedInlineData,
            unavailable: unavailable
        )
    }
}

struct RemoteToolCall: Equatable {
    let callId: String
    let name: String?
    let argsRaw: String?
    let phase: RemoteToolPhase?
    var state: String?
    var output: String?
    var images: [RemoteHistoryImage]
}

/// `todo_write` 的 phase 是 `{index, total, label}` 对象，不是字符串；保留结构化字段并给可读摘要。
struct RemoteToolPhase: Equatable {
    let index: Int?
    let total: Int?
    let label: String?

    var displayText: String {
        var prefix = ""
        if let index { prefix = "\(index)" }
        if let total { prefix += "/\(total)" }
        if let label, !label.isEmpty {
            return prefix.isEmpty ? label : "\(prefix) · \(label)"
        }
        return prefix
    }

    static func parse(_ raw: JSONObject?) -> RemoteToolPhase? {
        guard let raw else { return nil }
        return RemoteToolPhase(index: RemoteHistoryJSON.int(raw["index"]),
                               total: RemoteHistoryJSON.int(raw["total"]),
                               label: RemoteHistoryJSON.string(raw["label"]))
    }
}

/// 线上 `actualModel` / `modelTrail[]` 是 `{provider, model}` 对象。
struct RemoteModelRef: Equatable {
    let provider: String?
    let model: String

    var displayText: String {
        if let provider, !provider.isEmpty { return "\(provider)/\(model)" }
        return model
    }

    static func parse(_ raw: JSONObject?) -> RemoteModelRef? {
        guard let raw, let model = RemoteHistoryJSON.string(raw["model"]), !model.isEmpty else { return nil }
        return RemoteModelRef(provider: RemoteHistoryJSON.string(raw["provider"]), model: model)
    }
}

/// `ask_user_question` 折出的结构化问答行（text 为空，内容全在 questionReply）。
struct RemoteQuestionEntry: Equatable {
    let id: String
    let question: String
    let header: String?
}

struct RemoteAnswerEntry: Equatable {
    let id: String
    let selected: [String]
    let custom: String?
}

struct RemoteQuestionReply: Equatable {
    let callId: String?
    let questions: [RemoteQuestionEntry]
    let answers: [RemoteAnswerEntry]

    var displayText: String? {
        guard !questions.isEmpty else { return nil }
        var lines: [String] = []
        for question in questions {
            let header = question.header.map { "\($0)：" } ?? ""
            lines.append("问：\(header)\(question.question)")
            if let answer = answers.first(where: { $0.id == question.id }) {
                var choices = answer.selected
                if let custom = answer.custom, !custom.isEmpty { choices.append(custom) }
                lines.append("答：\(choices.isEmpty ? "未选择" : choices.joined(separator: "、"))")
            }
        }
        return lines.joined(separator: "\n")
    }

    static func parse(_ raw: JSONObject?) -> RemoteQuestionReply? {
        guard let raw else { return nil }
        let questions = RemoteHistoryJSON.array(raw["questions"]).compactMap { value -> RemoteQuestionEntry? in
            guard let dict = value as? JSONObject,
                  let id = RemoteHistoryJSON.string(dict["id"]), !id.isEmpty,
                  let question = RemoteHistoryJSON.string(dict["question"]), !question.isEmpty else { return nil }
            return RemoteQuestionEntry(id: id,
                                       question: question,
                                       header: RemoteHistoryJSON.string(dict["header"]))
        }
        let answers = RemoteHistoryJSON.array(raw["answers"]).compactMap { value -> RemoteAnswerEntry? in
            guard let dict = value as? JSONObject,
                  let id = RemoteHistoryJSON.string(dict["id"]), !id.isEmpty else { return nil }
            return RemoteAnswerEntry(id: id,
                                     selected: RemoteHistoryJSON.array(dict["selected"]).compactMap { RemoteHistoryJSON.string($0) },
                                     custom: RemoteHistoryJSON.string(dict["custom"]))
        }
        guard !questions.isEmpty || !answers.isEmpty else { return nil }
        return RemoteQuestionReply(callId: RemoteHistoryJSON.string(raw["callId"]),
                                   questions: questions,
                                   answers: answers)
    }
}

enum RemoteHistoryBlock: Equatable {
    case text(String)
    case image(RemoteHistoryImage)
    case toolCall(RemoteToolCall)
    case unknown(type: String, text: String?)
}

struct RemoteTurnStep: Equatable {
    let kind: String
    let seq: Int?
    let index: Int?
    let summary: String?
    let callId: String?
    let name: String?
    var state: String?
    let resultSeq: Int?

    static func parse(_ dict: JSONObject) -> RemoteTurnStep {
        RemoteTurnStep(kind: RemoteHistoryJSON.string(dict["kind"]) ?? "unknown",
                       seq: RemoteHistoryJSON.int(dict["seq"]),
                       index: RemoteHistoryJSON.int(dict["index"]),
                       summary: RemoteHistoryJSON.string(dict["summary"]),
                       callId: RemoteHistoryJSON.string(dict["callId"]),
                       name: RemoteHistoryJSON.string(dict["name"]),
                       state: RemoteHistoryJSON.string(dict["state"]),
                       resultSeq: RemoteHistoryJSON.int(dict["resultSeq"]))
    }
}

struct RemoteTurnProcess: Equatable {
    let count: Int
    var steps: [RemoteTurnStep]
    let stepsTruncated: Bool
    let startSeq: Int?

    static func parse(_ raw: JSONObject?) -> RemoteTurnProcess? {
        guard let raw else { return nil }
        let steps = RemoteHistoryJSON.array(raw["steps"]).compactMap { value -> RemoteTurnStep? in
            guard let dict = value as? JSONObject else { return nil }
            return RemoteTurnStep.parse(dict)
        }
        let count = RemoteHistoryJSON.int(raw["count"]) ?? steps.count
        return RemoteTurnProcess(count: count,
                                 steps: steps,
                                 stepsTruncated: RemoteHistoryJSON.bool(raw["stepsTruncated"]) ?? false,
                                 startSeq: RemoteHistoryJSON.int(raw["startSeq"]))
    }
}

struct RemoteTokenUsage: Equatable {
    let uncachedInputTokens: Int
    let outputTokens: Int
    let cacheReadTokens: Int
    let cacheWriteTokens: Int

    static func parse(_ raw: JSONObject?) -> RemoteTokenUsage? {
        guard let raw else { return nil }
        return RemoteTokenUsage(
            uncachedInputTokens: RemoteHistoryJSON.int(raw["uncachedInputTokens"]) ?? 0,
            outputTokens: RemoteHistoryJSON.int(raw["outputTokens"]) ?? 0,
            cacheReadTokens: RemoteHistoryJSON.int(raw["cacheReadTokens"]) ?? 0,
            cacheWriteTokens: RemoteHistoryJSON.int(raw["cacheWriteTokens"]) ?? 0
        )
    }
}

struct RemoteMessageTiming: Equatable {
    let runMs: Double?
    let ttftMs: Double?
    let decodeMs: Double?
    let outputTokens: Double?

    static func parse(_ raw: JSONObject?) -> RemoteMessageTiming? {
        guard let raw else { return nil }
        return RemoteMessageTiming(
            runMs: RemoteHistoryJSON.double(raw["runMs"]),
            ttftMs: RemoteHistoryJSON.double(raw["ttftMs"]),
            decodeMs: RemoteHistoryJSON.double(raw["decodeMs"]),
            outputTokens: RemoteHistoryJSON.double(raw["outputTokens"])
        )
    }
}

struct RemotePresentedFile: Equatable {
    let path: String
    let description: String?
}

struct RemoteFileChange: Equatable {
    let path: String
    let added: Int?
    let removed: Int?
}

struct RemoteToolResultPatch: Equatable {
    let callId: String
    let state: String?
    let output: String?
    let images: [RemoteHistoryImage]

    static func parse(_ raw: JSONObject) -> RemoteToolResultPatch? {
        let callId = RemoteHistoryJSON.string(raw["callId"]) ?? ""
        guard !callId.isEmpty else { return nil }
        let images = RemoteHistoryJSON.array(raw["images"]).compactMap { value -> RemoteHistoryImage? in
            guard let dict = value as? JSONObject else { return nil }
            return RemoteHistoryImage.parse(dict)
        }
        return RemoteToolResultPatch(
            callId: callId,
            state: RemoteHistoryJSON.string(raw["state"]),
            output: RemoteHistoryJSON.displayText(raw["output"]),
            images: images
        )
    }
}

/// 单条历史行。普通消息带 role；结构化行无 role、由 kind 区分。未知 kind 也保留为一行。
struct RemoteHistoryItem: Identifiable, Equatable {
    let id: String
    let seq: Int
    let time: Double?
    let turn: Int?
    let role: String?
    /// 服务端对用户消息回带的移动端 clientMessageId（仅普通 user 消息可能有）；用于与本地乐观行对账。
    let clientMessageId: String?
    let kind: String?
    let text: String
    var blocks: [RemoteHistoryBlock]
    let images: [RemoteHistoryImage]
    let unavailableImages: [RemoteHistoryImage]
    var turnProcess: RemoteTurnProcess?
    let usage: RemoteTokenUsage?
    let timing: RemoteMessageTiming?
    let presentedFiles: [RemotePresentedFile]
    let fileChanges: [RemoteFileChange]
    let producedFiles: [String]
    let state: String?
    let summary: String?
    let errorText: String?
    let status: String?
    let name: String?
    let detailMessage: String?
    let retry: Int?
    let maxRetries: Int?
    let delayMs: Double?
    let shadowedItemCount: Int?
    let shadowedTokenCount: Int?
    let compactionTitle: String?
    let compactionFallbackSummary: String?
    let turnLifecycleState: String?
    let turnLifecycleStartedAt: Double?
    let turnLifecycleEndedAt: Double?
    let step: Int?
    let retryFailureCode: String?
    let retryFailureMessage: String?
    let errorCode: String?
    let actualModel: RemoteModelRef?
    let questionReply: RemoteQuestionReply?

    var isUserMessage: Bool {
        role == "user"
    }

    var isMessage: Bool {
        role == "user" || role == "assistant"
    }

    var toolCalls: [RemoteToolCall] {
        blocks.compactMap { block in
            if case .toolCall(let call) = block { return call }
            return nil
        }
    }

    var blockImages: [RemoteHistoryImage] {
        blocks.compactMap { block in
            if case .image(let image) = block { return image }
            return nil
        }
    }

    var blockTexts: [String] {
        blocks.compactMap { block in
            if case .text(let text) = block, !text.isEmpty { return text }
            return nil
        }
    }

    var unknownBlocks: [RemoteHistoryBlock] {
        blocks.filter { block in
            if case .unknown = block { return true }
            return false
        }
    }

    static func parse(_ raw: JSONObject) -> RemoteHistoryItem? {
        guard let id = RemoteHistoryJSON.string(raw["id"]), !id.isEmpty,
              let seq = RemoteHistoryJSON.int(raw["seq"]) else {
            return nil
        }
        let blocks = RemoteHistoryJSON.array(raw["blocks"]).compactMap { value -> RemoteHistoryBlock? in
            guard let dict = value as? JSONObject else { return nil }
            return parseBlock(dict)
        }
        var text = RemoteHistoryJSON.string(raw["text"]) ?? ""
        if text.isEmpty {
            text = blocks.compactMap { block -> String? in
                if case .text(let value) = block, !value.isEmpty { return value }
                return nil
            }.joined(separator: "\n\n")
        }
        let images = RemoteHistoryJSON.array(raw["images"]).compactMap { value -> RemoteHistoryImage? in
            guard let dict = value as? JSONObject else { return nil }
            return RemoteHistoryImage.parse(dict)
        }
        let unavailableImages = RemoteHistoryJSON.array(raw["unavailableImages"]).compactMap { value -> RemoteHistoryImage? in
            guard let dict = value as? JSONObject else { return nil }
            return RemoteHistoryImage.parse(dict, unavailable: true)
        }
        let presentedFiles = RemoteHistoryJSON.array(raw["presentedFiles"]).compactMap { value -> RemotePresentedFile? in
            guard let dict = value as? JSONObject,
                  let path = RemoteHistoryJSON.string(dict["path"]), !path.isEmpty else { return nil }
            return RemotePresentedFile(path: path, description: RemoteHistoryJSON.string(dict["description"]))
        }
        let fileChanges = RemoteHistoryJSON.array(raw["fileChanges"]).compactMap { value -> RemoteFileChange? in
            guard let dict = value as? JSONObject,
                  let path = RemoteHistoryJSON.string(dict["path"]), !path.isEmpty else { return nil }
            return RemoteFileChange(path: path,
                                    added: RemoteHistoryJSON.int(dict["added"]),
                                    removed: RemoteHistoryJSON.int(dict["removed"]))
        }
        let producedFiles = RemoteHistoryJSON.array(raw["producedFiles"]).compactMap { RemoteHistoryJSON.string($0) }
        let lifecycle = RemoteHistoryJSON.dict(raw["turnLifecycle"])
        let failure = RemoteHistoryJSON.dict(raw["failure"])
        let errorText = RemoteHistoryJSON.displayText(raw["error"])
            ?? RemoteHistoryJSON.displayText(failure?["message"])
            ?? RemoteHistoryJSON.string(failure?["code"])
        let actualModel = RemoteModelRef.parse(RemoteHistoryJSON.dict(raw["actualModel"]))
            ?? RemoteHistoryJSON.string(raw["actualModel"]).flatMap { text in
                text.isEmpty ? nil : RemoteModelRef(provider: nil, model: text)
            }

        return RemoteHistoryItem(
            id: id,
            seq: seq,
            time: RemoteHistoryJSON.double(raw["time"]),
            turn: RemoteHistoryJSON.int(raw["turn"]),
            role: RemoteHistoryJSON.string(raw["role"]),
            clientMessageId: RemoteHistoryJSON.string(raw["clientMessageId"]),
            kind: RemoteHistoryJSON.string(raw["kind"]),
            text: text,
            blocks: blocks,
            images: images,
            unavailableImages: unavailableImages,
            turnProcess: RemoteTurnProcess.parse(RemoteHistoryJSON.dict(raw["turnProcess"])),
            usage: RemoteTokenUsage.parse(RemoteHistoryJSON.dict(raw["usage"])),
            timing: RemoteMessageTiming.parse(RemoteHistoryJSON.dict(raw["timing"])),
            presentedFiles: presentedFiles,
            fileChanges: fileChanges,
            producedFiles: producedFiles,
            state: RemoteHistoryJSON.string(raw["state"]),
            summary: RemoteHistoryJSON.string(raw["summary"]),
            errorText: errorText,
            status: RemoteHistoryJSON.string(raw["status"]),
            name: RemoteHistoryJSON.string(raw["name"]),
            detailMessage: RemoteHistoryJSON.displayText(raw["message"]) ?? RemoteHistoryJSON.displayText(raw["text"]),
            retry: RemoteHistoryJSON.int(raw["retry"]),
            maxRetries: RemoteHistoryJSON.int(raw["maxRetries"]),
            delayMs: RemoteHistoryJSON.double(raw["delayMs"]),
            shadowedItemCount: RemoteHistoryJSON.int(raw["shadowedItemCount"]),
            shadowedTokenCount: RemoteHistoryJSON.int(raw["shadowedTokenCount"]),
            compactionTitle: RemoteHistoryJSON.string(raw["compactionTitle"]),
            compactionFallbackSummary: RemoteHistoryJSON.string(raw["compactionFallbackSummary"]),
            turnLifecycleState: RemoteHistoryJSON.string(lifecycle?["state"]),
            turnLifecycleStartedAt: RemoteHistoryJSON.double(lifecycle?["startedAt"]),
            turnLifecycleEndedAt: RemoteHistoryJSON.double(lifecycle?["endedAt"]),
            step: RemoteHistoryJSON.int(raw["step"]),
            retryFailureCode: RemoteHistoryJSON.string(failure?["code"]),
            retryFailureMessage: RemoteHistoryJSON.string(failure?["message"]),
            errorCode: RemoteHistoryJSON.string(raw["code"]) ?? RemoteHistoryJSON.string(failure?["code"]),
            actualModel: actualModel,
            questionReply: RemoteQuestionReply.parse(RemoteHistoryJSON.dict(raw["questionReply"]))
        )
    }

    private static func parseBlock(_ raw: JSONObject) -> RemoteHistoryBlock? {
        let type = RemoteHistoryJSON.string(raw["type"]) ?? ""
        switch type {
        case "text":
            let value = RemoteHistoryJSON.string(raw["text"]) ?? ""
            return value.isEmpty ? nil : .text(value)
        case "image":
            return .image(RemoteHistoryImage.parse(raw))
        case "tool-call":
            let images = RemoteHistoryJSON.array(raw["images"]).compactMap { value -> RemoteHistoryImage? in
                guard let dict = value as? JSONObject else { return nil }
                return RemoteHistoryImage.parse(dict)
            }
            let phase: RemoteToolPhase?
            if let phaseDict = RemoteHistoryJSON.dict(raw["phase"]) {
                phase = RemoteToolPhase.parse(phaseDict)
            } else if let phaseText = RemoteHistoryJSON.string(raw["phase"]), !phaseText.isEmpty {
                phase = RemoteToolPhase(index: nil, total: nil, label: phaseText)
            } else {
                phase = nil
            }
            let call = RemoteToolCall(
                callId: RemoteHistoryJSON.string(raw["callId"]) ?? "",
                name: RemoteHistoryJSON.string(raw["name"]),
                argsRaw: RemoteHistoryJSON.displayText(raw["argsRaw"]),
                phase: phase,
                state: RemoteHistoryJSON.string(raw["state"]),
                output: RemoteHistoryJSON.displayText(raw["output"]),
                images: images
            )
            return .toolCall(call)
        default:
            return .unknown(type: type.isEmpty ? "unknown" : type,
                            text: RemoteHistoryJSON.displayText(raw["text"]) ?? RemoteHistoryJSON.string(raw["summary"]))
        }
    }
}

struct RemoteHistoryPage: Equatable {
    let items: [RemoteHistoryItem]
    let hasMore: Bool
    let lastSeq: Int?
    let oldestSeq: Int?
    let resyncRequired: Bool
    let toolResults: [RemoteToolResultPatch]

    static func parse(_ reply: JSONObject) throws -> RemoteHistoryPage {
        guard let rawItems = reply["items"] as? [Any] else {
            throw AIHubDirectError.invalidResponse
        }
        let items = rawItems.compactMap { value -> RemoteHistoryItem? in
            guard let dict = value as? JSONObject else { return nil }
            return RemoteHistoryItem.parse(dict)
        }
        let patches = RemoteHistoryJSON.array(reply["toolResults"]).compactMap { value -> RemoteToolResultPatch? in
            guard let dict = value as? JSONObject else { return nil }
            return RemoteToolResultPatch.parse(dict)
        }
        return RemoteHistoryPage(
            items: items,
            hasMore: RemoteHistoryJSON.bool(reply["hasMore"]) ?? false,
            lastSeq: RemoteHistoryJSON.int(reply["lastSeq"]),
            oldestSeq: RemoteHistoryJSON.int(reply["oldestSeq"]),
            resyncRequired: RemoteHistoryJSON.bool(reply["resyncRequired"]) ?? false,
            toolResults: patches
        )
    }
}

/// 历史页合并与 toolResults 补丁。按 id 去重，再按 seq 升序（同 seq 用 id 稳定排序）。
enum RemoteHistoryMerge {
    static func merge(existing: [RemoteHistoryItem],
                      incoming: [RemoteHistoryItem],
                      preferIncoming: Bool) -> [RemoteHistoryItem] {
        var byID: [String: RemoteHistoryItem] = [:]
        for item in existing {
            byID[item.id] = item
        }
        for item in incoming {
            if preferIncoming || byID[item.id] == nil {
                byID[item.id] = item
            }
        }
        return sortedItems(byID.values)
    }

    /// 向前翻页：同一 id 保守保留已有行（较新/更终态，如 command done、compaction done、retry started），
    /// 旧页只补缺失的 id，避免老页把终态回退成 running/scheduled；toolResults 补丁随后单独应用。
    static func mergeOlder(existing: [RemoteHistoryItem],
                           incoming: [RemoteHistoryItem]) -> [RemoteHistoryItem] {
        var byID: [String: RemoteHistoryItem] = [:]
        for item in existing {
            byID[item.id] = item
        }
        for item in incoming where byID[item.id] == nil {
            byID[item.id] = item
        }
        return sortedItems(byID.values)
    }

    private static func sortedItems(_ items: Dictionary<String, RemoteHistoryItem>.Values) -> [RemoteHistoryItem] {
        return items.sorted { lhs, rhs in
            if lhs.seq == rhs.seq { return lhs.id < rhs.id }
            return lhs.seq < rhs.seq
        }
    }

    /// 应用 toolResults 补丁并返回内容真正变化的 item id（供上层只重映射受影响行，避免全量重算）。
    @discardableResult
    static func applyToolPatches(_ patches: [RemoteToolResultPatch], to items: inout [RemoteHistoryItem]) -> [String] {
        guard !patches.isEmpty else { return [] }
        var byCallId: [String: RemoteToolResultPatch] = [:]
        for patch in patches {
            byCallId[patch.callId] = patch
        }
        var changedIDs: [String] = []
        var changedSet: Set<String> = []
        for index in items.indices {
            var itemChanged = false
            for blockIndex in items[index].blocks.indices {
                guard case .toolCall(var call) = items[index].blocks[blockIndex],
                      let patch = byCallId[call.callId] else { continue }
                var callChanged = false
                if let state = patch.state, call.state != state {
                    call.state = state
                    callChanged = true
                }
                if let output = patch.output, call.output != output {
                    call.output = output
                    callChanged = true
                }
                if !patch.images.isEmpty, call.images != patch.images {
                    call.images = patch.images
                    callChanged = true
                }
                if callChanged {
                    items[index].blocks[blockIndex] = .toolCall(call)
                    itemChanged = true
                }
            }
            if var process = items[index].turnProcess {
                var processChanged = false
                for stepIndex in process.steps.indices {
                    guard let callId = process.steps[stepIndex].callId,
                          let patch = byCallId[callId],
                          let state = patch.state else { continue }
                    if process.steps[stepIndex].state != state {
                        process.steps[stepIndex].state = state
                        processChanged = true
                    }
                }
                if processChanged {
                    items[index].turnProcess = process
                    itemChanged = true
                }
            }
            if itemChanged, changedSet.insert(items[index].id).inserted {
                changedIDs.append(items[index].id)
            }
        }
        return changedIDs
    }
}

/// 展示口径：同一 turn 的文件/用量/耗时元数据只在最后一条带正文的助手行出现，避免中间工具行重复刷屏。
enum RemoteHistoryPresentation {
    static func metadataRowIDs(in items: [RemoteHistoryItem]) -> Set<String> {
        var latestByTurn: [Int: (id: String, seq: Int)] = [:]
        var untaggedTextIDs: Set<String> = []
        for item in items where item.role == "assistant" && !item.text.isEmpty {
            if let turn = item.turn {
                if let existing = latestByTurn[turn], existing.seq >= item.seq { continue }
                latestByTurn[turn] = (item.id, item.seq)
            } else {
                untaggedTextIDs.insert(item.id)
            }
        }
        return Set(latestByTurn.values.map { $0.id }).union(untaggedTextIDs)
    }
}
