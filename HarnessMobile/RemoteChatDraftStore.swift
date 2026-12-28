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

    private var drafts: [String: Draft] = [:]
    private var focusKey: String?

    static func key(profileID: UUID, sessionID: String) -> String {
        "remote|\(profileID.uuidString)|\(sessionID)"
    }

    func text(for key: String) -> String { drafts[key]?.text ?? "" }
    func images(for key: String) -> [PendingImageAttachment] { drafts[key]?.images ?? [] }
    func files(for key: String) -> [PendingFileAttachment] { drafts[key]?.files ?? [] }

    func setText(_ text: String, for key: String) {
        var draft = drafts[key] ?? Draft()
        draft.text = text
        store(draft, for: key)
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

    /// 失败恢复时避免与当前新草稿冲突：只补入尚未存在的附件，不改正文与图片。
    func appendFilesIfMissing(_ files: [PendingFileAttachment], for key: String) {
        guard !files.isEmpty else { return }
        var draft = drafts[key] ?? Draft()
        let existing = Set(draft.files.map(\.id))
        let additions = files.filter { !existing.contains($0.id) }
        guard !additions.isEmpty else { return }
        draft.files.append(contentsOf: additions)
        store(draft, for: key)
    }

    func removeFile(id: UUID, for key: String) {
        guard var draft = drafts[key] else { return }
        draft.files.removeAll { $0.id == id }
        store(draft, for: key)
    }

    func clear(for key: String) {
        drafts.removeValue(forKey: key)
        if focusKey == key { focusKey = nil }
    }

    /// 发送失败恢复草稿：只在当前草稿为空时回填，不覆盖用户新输入。
    func restoreTextIfEmpty(_ text: String, for key: String) {
        guard !text.isEmpty else { return }
        let existing = drafts[key]?.text ?? ""
        guard existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        setText(text, for: key)
    }

    /// 发送失败/取消一次性回填文字、图片与文件：仅当当前草稿完全为空时写入，无内容不写。
    func restoreIfEmpty(text: String,
                        images: [PendingImageAttachment],
                        files: [PendingFileAttachment] = [],
                        for key: String) {
        guard (drafts[key]?.isEmpty ?? true), !text.isEmpty || !images.isEmpty || !files.isEmpty else { return }
        var draft = drafts[key] ?? Draft()
        draft.text = text
        draft.images = images
        draft.files = files
        store(draft, for: key)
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
        drafts = drafts.filter { !$0.key.hasPrefix(prefix) }
        if let focusKey, focusKey.hasPrefix(prefix) { self.focusKey = nil }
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
