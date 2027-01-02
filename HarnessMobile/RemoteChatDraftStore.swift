import Combine
import Foundation

/// 远程会话草稿存储（App 根级持有、仅内存、不落明文磁盘）。
/// 按 `profile.id + sessionID` 隔离：从远程会话返回列表、切换 Tab、重新进入同一会话都恢复草稿；
/// 发送时清空（失败按原语义恢复）、用户主动清空或删除电脑档案时一并清除。
@MainActor
final class RemoteChatDraftStore: ObservableObject {
    struct Draft: Equatable {
        var text: String = ""
        var images: [PendingImageAttachment] = []
        var files: [PendingFileAttachment] = []

        var isEmpty: Bool {
            text.isEmpty && images.isEmpty && files.isEmpty
        }
    }

    /// clientMessageId 用于服务端幂等，attempt 每次重试都不同，只能结算一次。
    struct Submission {
        let attempt = UUID()
        let clientMessageId: String
        let key: String
        let content: Draft
    }

    /// 输入框只回传整串值，没有编辑区间。用编辑类型 + 后缀追加量 + 锁存判定 T 是否仍是原前缀。
    /// 一旦经历清空或整段替换（clear/replace），`baseIntact` 永久锁存为 false：
    /// 之后即便重输同文 T，也视为用户的新输入，受理时不误删。
    private struct BusyClaim {
        let attempt: UUID
        let baseText: String
        var appendedText: String = ""
        var baseIntact: Bool
        var editKind: EditKind = .untouched
        var revision: UInt64 = 0

        enum EditKind: Equatable {
            case untouched, append, replace, clear
        }
    }

    private var submissions: [UUID: Submission] = [:]
    private var busyClaims: [String: BusyClaim] = [:]
    /// 各 RemoteConversationStore 的 pendingRetry 外部文件引用：跨 store/跨 profile 同 URL 不提前删除。
    private var externalRetainers: [UUID: Set<URL>] = [:]
    /// 外部换稿、旧页面的 HTTP 回执也要唤醒重新进入同一会话的输入框。
    let settled = PassthroughSubject<String, Never>()
    private var drafts: [String: Draft] = [:]
    private var inputSerial: UInt64 = 0
    private var inputGenerations: [String: UInt64] = [:]
    private var focusKey: String?

    static func key(profileID: UUID, sessionID: String) -> String {
        "remote|\(profileID.uuidString)|\(sessionID)"
    }

    func text(for key: String) -> String { drafts[key]?.text ?? "" }
    func images(for key: String) -> [PendingImageAttachment] { drafts[key]?.images ?? [] }
    func files(for key: String) -> [PendingFileAttachment] { drafts[key]?.files ?? [] }

    /// 空输入框也登记；删除 profile 后再访问同一 key 只能取得新代次，不能重用初值。
    func inputGeneration(for key: String) -> UInt64 {
        if let generation = inputGenerations[key] { return generation }
        inputSerial &+= 1
        inputGenerations[key] = inputSerial
        return inputSerial
    }

    private func publishReplacement(for key: String) {
        inputGenerations[key] = nil
        settled.send(key)
    }

    func setText(_ text: String, for key: String, userEdit: Bool = false) {
        var draft = drafts[key] ?? Draft()
        if !userEdit, text.isEmpty { HMComposerImports.shared.cancel(for: key) }
        if var claim = busyClaims[key] {
            if claim.baseText.isEmpty {
                claim.appendedText = text
            } else if !userEdit {
                claim.baseIntact = false
                claim.editKind = text.isEmpty ? .clear : .replace
                claim.revision &+= 1
            } else if text == draft.text {
                // 无变化重发绑定：保持原编辑类型与追加关系。
            } else if text.isEmpty {
                claim.baseIntact = false
                claim.editKind = .clear
                claim.appendedText = ""
                claim.revision &+= 1
            } else if claim.baseIntact, text.hasPrefix(claim.baseText) {
                // 原 T 前缀完整：后续无论追加还是 U 内删改，剩余后缀都是当前 U；破坏 T 才锁 replace。
                claim.appendedText = String(text.dropFirst(claim.baseText.count))
                claim.editKind = .append
                claim.revision &+= 1
            } else {
                claim.baseIntact = false
                claim.editKind = .replace
                claim.revision &+= 1
            }
            busyClaims[key] = claim
        }
        draft.text = text
        store(draft, for: key)
        if !userEdit { publishReplacement(for: key) }
    }

    func appendImages(_ images: [PendingImageAttachment], for key: String) {
        guard !images.isEmpty else { return }
        var draft = drafts[key] ?? Draft()
        draft.images.append(contentsOf: images)
        store(draft, for: key)
    }

    func removeImage(id: UUID, for key: String) {
        guard var draft = drafts[key] else { return }
        draft.images.removeAll { $0.id == id }
        store(draft, for: key)
    }

    func appendFiles(_ files: [PendingFileAttachment], for key: String) {
        guard !files.isEmpty else { return }
        var draft = drafts[key] ?? Draft()
        draft.files.append(contentsOf: files)
        store(draft, for: key)
    }

    func removeFile(id: UUID, for key: String) {
        guard var draft = drafts[key] else { return }
        draft.files.removeAll { $0.id == id }
        store(draft, for: key)
    }

    func clear(for key: String) {
        // 远程新建草稿首发成功也走这里，在导航到真实 session 之前撤销旧导入。
        HMComposerImports.shared.cancel(for: key)
        if var claim = busyClaims[key] {
            claim.baseIntact = false
            claim.editKind = .clear
            claim.appendedText = ""
            claim.revision &+= 1
            busyClaims[key] = claim
        }
        drafts.removeValue(forKey: key)
        if focusKey == key { focusKey = nil }
        publishReplacement(for: key)
    }

    func begin(clientMessageId: String, key: String, text: String, images: [Data], busy: Bool) -> Submission? {
        // 同一会话换页后仍可能有回执在途，不能让两个请求同时认领同一份草稿。
        guard busyClaims[key] == nil else { return nil }
        var current = drafts[key] ?? Draft()
        let ownsText = current.text.trimmingCharacters(in: .whitespacesAndNewlines) == text
        let original = ownsText ? current.text : text
        var available = current.images
        let sentImages = images.enumerated().map { index, data -> PendingImageAttachment in
            if let match = available.firstIndex(where: { $0.data == data }) {
                return available.remove(at: match)
            }
            return PendingImageAttachment(data: data, mediaType: "image/jpeg", name: "photo-\(index + 1).jpg")
        }
        let content = Draft(text: original, images: sentImages, files: current.files)
        let request = Submission(clientMessageId: clientMessageId, key: key, content: content)
        submissions[request.attempt] = request
        if busy {
            busyClaims[key] = BusyClaim(attempt: request.attempt,
                                        baseText: original,
                                        baseIntact: ownsText)
        } else {
            HMComposerImports.shared.cancel(for: key)
            if ownsText { current.text = "" }
            current.images = available
            current.files = []
            store(current, for: key)
            publishReplacement(for: key)
        }
        return request
    }

    private static func join(_ first: String, _ second: String) -> String {
        guard !first.isEmpty, !second.isEmpty else { return first + second }
        return first + (first.hasSuffix("\n") ? "" : "\n") + second
    }

    /// 普通发送在 begin 时已取走内容。忙发在 accepted 后才交还编辑权。
    /// 同一 MainActor 事务内完成认领、合并和释放，失败恢复不依赖当前页面。
    func finish(_ request: Submission, accepted: Bool) {
        guard submissions.removeValue(forKey: request.attempt) != nil else { return }
        let key = request.key
        let content = request.content
        var draft = drafts[key] ?? Draft()
        let oldText = draft.text
        let hadDraft = !draft.isEmpty
        let busy = busyClaims[key]?.attempt == request.attempt
        let claim = busy ? busyClaims.removeValue(forKey: key) : nil
        if accepted {
            guard busy else { return }
            if let claim, !claim.baseText.isEmpty, claim.baseIntact {
                // 当前正文仍是 T + U（U 可能为空）：只移除本次快照 T，保留用户追加的 U。
                if draft.text == claim.baseText + claim.appendedText {
                    draft.text = claim.appendedText
                } else if draft.text.hasPrefix(claim.baseText) {
                    draft.text = String(draft.text.dropFirst(claim.baseText.count))
                }
                // 若用户清空了 T 又重输、或整段替换（baseIntact=false），不动新正文。
            }
            let imageIDs = Set(content.images.map(\.id))
            let fileIDs = Set(content.files.map(\.id))
            draft.images.removeAll { imageIDs.contains($0.id) }
            draft.files.removeAll { fileIDs.contains($0.id) }
        } else {
            if !busy {
                // 普通发送已移走的 A 与用户重输的同文是两份数据，始终分别保留。
                if !content.text.isEmpty { draft.text = Self.join(content.text, draft.text) }
            } else if let claim, !claim.baseText.isEmpty {
                // 忙发失败：T 在草稿中恰好出现一次，U 保留。
                if claim.baseIntact {
                    // T 仍作为独立前缀在草稿中（draft.text = T + U），不再 prepend 出第二份 T。
                } else {
                    let trimmedT = claim.baseText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let currentTrimmed = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if draft.text.isEmpty {
                        draft.text = claim.baseText
                    } else if currentTrimmed == trimmedT {
                        // 用户清空后重输同文 T：草稿里已有一份 T，不重复叠加也不吞掉。
                    } else {
                        draft.text = Self.join(claim.baseText, draft.text)
                    }
                }
            } else if claim == nil, !content.text.isEmpty {
                draft.text = Self.join(content.text, draft.text)
            }
            var imageIDs = Set(draft.images.map(\.id))
            draft.images.append(contentsOf: content.images.filter { imageIDs.insert($0.id).inserted })
            var fileIDs = Set(draft.files.map(\.id))
            draft.files.append(contentsOf: content.files.filter { fileIDs.insert($0.id).inserted })
        }
        let cleared = accepted && hadDraft && draft.isEmpty
        if cleared { HMComposerImports.shared.cancel(for: key) }
        store(draft, for: key)
        if cleared || draft.text != oldText { publishReplacement(for: key) } else { settled.send(key) }
    }

    /// 登记/更新某个 store 在 pendingRetry 中持有的暂存文件 URL（空集合时移除该持有方）。
    func setExternalRetainer(_ token: UUID, urls: Set<URL>) {
        if urls.isEmpty { externalRetainers[token] = nil } else { externalRetainers[token] = urls }
    }

    /// 删除暂存副本前按 URL 查所有页面的草稿和在途请求。附件 ID 不同也可能引用同一文件。
    func unreferenced(_ files: [PendingFileAttachment]) -> [PendingFileAttachment] {
        guard !files.isEmpty else { return [] }
        let retained = Set(drafts.values.flatMap(\.files).compactMap(\.localFileURL))
            .union(submissions.values.flatMap(\.content.files).compactMap(\.localFileURL))
            .union(externalRetainers.values.reduce(into: Set<URL>()) { $0.formUnion($1) })
        return files.filter { file in
            guard let url = file.localFileURL else { return false }
            return !retained.contains(url)
        }
    }

    func noteFocus(for key: String) {
        focusKey = key
    }

    func consumeFocus(for key: String) -> Bool {
        guard focusKey == key else { return false }
        focusKey = nil
        return true
    }

    /// 删除远程电脑档案时清掉该档案下所有会话草稿。
    func removeProfileDrafts(_ profileID: UUID) {
        let prefix = "remote|\(profileID.uuidString)|"
        HMComposerImports.shared.cancelProfile(prefix: prefix)
        var removedFiles = drafts.filter { $0.key.hasPrefix(prefix) }.values.flatMap(\.files)
        removedFiles += submissions.values.filter { $0.key.hasPrefix(prefix) }.flatMap(\.content.files)
        drafts = drafts.filter { !$0.key.hasPrefix(prefix) }
        submissions = submissions.filter { !$0.value.key.hasPrefix(prefix) }
        busyClaims = busyClaims.filter { !$0.key.hasPrefix(prefix) }
        if let focusKey, focusKey.hasPrefix(prefix) { self.focusKey = nil }
        for key in inputGenerations.keys.filter({ $0.hasPrefix(prefix) }) { publishReplacement(for: key) }
        // 只删除已无引用（其他 profile/会话草稿、在途 submission、外部 pendingRetry 均未引用）的暂存文件。
        let orphans = unreferenced(removedFiles)
        for file in orphans {
            if let url = file.localFileURL { try? FileManager.default.removeItem(at: url) }
        }
    }

    private func store(_ draft: Draft, for key: String) {
        if draft.isEmpty {
            drafts.removeValue(forKey: key)
            if focusKey == key { focusKey = nil }
        } else {
            drafts[key] = draft
        }
    }
}
