import Foundation
import SwiftUI
import UIKit

/// 已加载消息里的真实图片（来自 ChatImageAttachment.data，只收当前已加载到手机的数据）。
struct SessionMediaImage: Identifiable, Equatable {
    let id: String
    let data: Data
    let name: String?
    let mediaType: String
    let roleLabel: String

    var title: String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "图片" : trimmed
    }

    var subtitle: String { "图片 · \(roleLabel)" }
}

/// 已加载消息里的真实文件（changedFiles / presentedFiles）与 http/https 链接；不请求额外服务端端点、不编造内容。
struct SessionMediaFile: Identifiable, Equatable {
    let id: String
    let path: String
    let description: String?
    let added: Int?
    let removed: Int?
}

struct SessionMediaLink: Identifiable, Equatable {
    let urlString: String
    var id: String { urlString }
    var url: URL? { URL(string: urlString) }
}

struct SessionMediaSnapshot: Equatable {
    let isRemote: Bool
    let images: [SessionMediaImage]
    let files: [SessionMediaFile]
    let links: [SessionMediaLink]
    /// 远程历史里尚未加载到真实像素或不可用的图片数量（只用于空态说明，不伪造缩略图）。
    let remoteUnavailableImageCount: Int

    static let empty = SessionMediaSnapshot(isRemote: false, files: [], links: [])

    init(isRemote: Bool,
         files: [SessionMediaFile],
         links: [SessionMediaLink],
         images: [SessionMediaImage] = [],
         remoteUnavailableImageCount: Int = 0) {
        self.isRemote = isRemote
        self.images = images
        self.files = files
        self.links = links
        self.remoteUnavailableImageCount = remoteUnavailableImageCount
    }

    init(messages: [ChatMessage], isRemote: Bool, remoteUnavailableImageCount: Int = 0) {
        var files: [SessionMediaFile] = []
        var seenPaths = Set<String>()
        var links: [SessionMediaLink] = []
        var seenLinks = Set<String>()
        var images: [SessionMediaImage] = []

        func appendFile(path rawPath: String, description: String?, added: Int?, removed: Int?) {
            let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty, seenPaths.insert(path).inserted else { return }
            files.append(SessionMediaFile(id: "media-file-\(path)",
                                          path: path,
                                          description: description,
                                          added: added,
                                          removed: removed))
        }

        for message in messages {
            for presented in message.presentedFiles {
                appendFile(path: presented.path,
                           description: presented.description,
                           added: nil,
                           removed: nil)
            }
            for changed in message.changedFiles {
                appendFile(path: changed.path,
                           description: nil,
                           added: changed.added,
                           removed: changed.removed)
            }
            let extracted = Self.links(in: message.text)
            for link in extracted where seenLinks.insert(link.urlString).inserted {
                links.append(link)
            }
        }

        // 图片按最新消息/最新图片在前；只收真实已经加载到 data 的附件。
        for message in messages.reversed() {
            let roleLabel: String
            switch message.role {
            case .user: roleLabel = "你"
            case .assistant: roleLabel = "助手"
            case .tool: roleLabel = "工具"
            }
            for attachment in message.images.reversed() {
                guard let data = attachment.data, !data.isEmpty else { continue }
                images.append(SessionMediaImage(id: "\(message.id.uuidString)-\(attachment.id)",
                                                data: data,
                                                name: attachment.name,
                                                mediaType: attachment.mediaType,
                                                roleLabel: roleLabel))
            }
        }
        self.init(isRemote: isRemote,
                  files: files,
                  links: links,
                  images: images,
                  remoteUnavailableImageCount: remoteUnavailableImageCount)
    }

    /// 远程历史：文件/链接来自真实已加载 RemoteHistoryItem；图片优先取已加载的真实字节/内联 data，
    /// 未加载的只计入 remoteUnavailableImageCount（空态说明），绝不拿文件缩略图或假图冒充。
    init(remoteHistoryItems items: [RemoteHistoryItem], attachmentData: [String: Data] = [:]) {
        var files: [SessionMediaFile] = []
        var seenPaths = Set<String>()
        var links: [SessionMediaLink] = []
        var seenLinks = Set<String>()
        var images: [SessionMediaImage] = []
        var seenImageIDs = Set<String>()
        var unavailableImages = 0

        for item in items {
            for presented in item.presentedFiles {
                let path = presented.path.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !path.isEmpty, seenPaths.insert(path).inserted else { continue }
                files.append(SessionMediaFile(id: "media-file-\(path)",
                                              path: path,
                                              description: presented.description,
                                              added: nil,
                                              removed: nil))
            }
            for changed in item.fileChanges {
                let path = changed.path.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !path.isEmpty, seenPaths.insert(path).inserted else { continue }
                files.append(SessionMediaFile(id: "media-file-\(path)",
                                              path: path,
                                              description: nil,
                                              added: changed.added,
                                              removed: changed.removed))
            }
            for link in Self.links(in: item.text) where seenLinks.insert(link.urlString).inserted {
                links.append(link)
            }
        }
        for item in items.reversed() {
            let roleLabel: String
            switch item.role {
            case "user": roleLabel = "你"
            case "assistant": roleLabel = "助手"
            default: roleLabel = "工具"
            }
            let descriptors = item.images + item.unavailableImages
            for (index, image) in descriptors.enumerated().reversed() {
                guard !image.unavailable else {
                    unavailableImages += 1
                    continue
                }
                let attachmentID = image.attachmentId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let suffix = attachmentID.isEmpty ? "inline" : attachmentID
                let id = "\(item.id)-img-\(index)-\(suffix)"
                let data = (!attachmentID.isEmpty ? attachmentData[attachmentID] : nil) ?? image.inlineData
                guard let data, !data.isEmpty, seenImageIDs.insert(id).inserted else {
                    unavailableImages += 1
                    continue
                }
                let rawType = image.mediaType?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                images.append(SessionMediaImage(id: id,
                                                data: data,
                                                name: image.name,
                                                mediaType: rawType.isEmpty ? "image/jpeg" : rawType,
                                                roleLabel: roleLabel))
            }
        }
        self.init(isRemote: true,
                  files: files,
                  links: links,
                  images: images,
                  remoteUnavailableImageCount: unavailableImages)
    }

    private static let linkRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "https?://[^\\s<>\"']+",
        options: [.caseInsensitive]
    )

    private static func links(in text: String) -> [SessionMediaLink] {
        guard !text.isEmpty, let regex = Self.linkRegex else { return [] }
        let trailingPunctuation = CharacterSet(charactersIn: ".,;:!?，。；：！？")
        let trailingBrackets = CharacterSet(charactersIn: ")]}>）】》")
        let ns = text as NSString
        var result: [SessionMediaLink] = []
        var seen = Set<String>()
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
        for match in matches {
            var candidate = ns.substring(with: match.range)
            while let last = candidate.unicodeScalars.last,
                  trailingPunctuation.contains(last) || trailingBrackets.contains(last) {
                candidate.removeLast()
            }
            guard let url = URL(string: candidate),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let host = url.host, !host.isEmpty,
                  seen.insert(candidate).inserted else { continue }
            result.append(SessionMediaLink(urlString: candidate))
        }
        return result
    }

    var isEmpty: Bool { images.isEmpty && files.isEmpty && links.isEmpty }
}

private enum SessionMediaTab: String, CaseIterable, Identifiable {
    case media
    case files
    case links

    var id: String { rawValue }

    var title: String {
        switch self {
        case .media: return "媒体"
        case .files: return "文件"
        case .links: return "链接"
        }
    }
}

private enum SessionMediaLayout: Equatable {
    case grid
    case list

    var next: SessionMediaLayout { self == .grid ? .list : .grid }
    var currentTitle: String { self == .grid ? "网格布局" : "列表布局" }
    /// 当前网格模式时按钮显示要切换到的列表图标；当前列表模式时显示要切换到的网格图标。
    var toggleSymbol: String { self == .grid ? "list.bullet" : "square.grid.2x2" }
    var toggleLabel: String { self == .grid ? "切换到列表布局" : "切换到网格布局" }
}

/// 会话「媒体」二级 Sheet：自绘玻璃顶栏 + 媒体/文件/链接三段胶囊 + 2 列网格/列表切换；
/// 只展示已加载消息中的真实图片、文件与链接。
struct SessionMediaSheet: View {
    let media: SessionMediaSnapshot
    var remoteInfoLoader: ArtifactRemoteInfoLoader? = nil
    var remoteDownloader: ArtifactRemoteDownloader? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    @State private var tab: SessionMediaTab = .media
    @State private var layout: SessionMediaLayout = .grid
    @State private var previewItem: ChatImagePreviewItem?

    private var cardFill: AnyShapeStyle {
        switch (colorScheme, colorSchemeContrast) {
        case (.dark, .increased): return AnyShapeStyle(Color.white.opacity(0.16))
        case (.dark, _): return AnyShapeStyle(Color.white.opacity(0.085))
        case (_, .increased): return AnyShapeStyle(Color.black.opacity(0.11))
        default: return AnyShapeStyle(Color.black.opacity(0.055))
        }
    }

    private var fileEntries: [ArtifactFileEntry] {
        media.files.map { file in
            if media.isRemote {
                return ArtifactFileEntry.remote(id: file.id,
                                                path: file.path,
                                                badge: file.description,
                                                added: file.added,
                                                removed: file.removed)
            }
            return ArtifactFileEntry.local(id: file.id,
                                           path: file.path,
                                           description: file.description,
                                           added: file.added,
                                           removed: file.removed)
        }
    }

    var body: some View {
        ZStack {
            HMSheetGlassBackground()
            VStack(spacing: 0) {
                topBar
                tabBar
                Rectangle()
                    .fill(HMColor.hairline.opacity(0.65))
                    .frame(height: 0.5)
                tabContent
                footer
            }
        }
        .tint(HMColor.accent)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(.clear)
        .fullScreenCover(item: $previewItem) { item in
            ChatImagePreviewView(item: item)
        }
    }

    // MARK: - 顶栏 / 分段

    private var topBar: some View {
        ZStack {
            Text("媒体")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(HMColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 0) {
                if tab == .media {
                    HMGlassChromeButton(systemName: layout.toggleSymbol,
                                        label: layout.toggleLabel,
                                        size: 44) {
                        toggleLayout()
                    }
                    .accessibilityValue(layout.currentTitle)
                } else {
                    Color.clear.frame(width: 44, height: 44)
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 0)
                HMGlassChromeButton(systemName: "xmark", label: "关闭媒体", size: 44) {
                    HMHaptics.tap()
                    dismiss()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(SessionMediaTab.allCases) { item in
                let selected = tab == item
                Button {
                    HMHaptics.select()
                    tab = item
                } label: {
                    Text(item.title)
                        .font(.system(size: 14, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? HMColor.textPrimary : HMColor.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.11))
                                    .overlay(
                                        Capsule().strokeBorder(
                                            Color.white.opacity(colorScheme == .dark ? 0.14 : 0.6),
                                            lineWidth: 0.5
                                        )
                                    )
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(4)
        .frame(height: 44)
        .background(Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05)))
        .overlay(Capsule().strokeBorder(HMColor.hairline.opacity(0.85), lineWidth: 0.5))
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    private func toggleLayout() {
        HMHaptics.tap()
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            layout = layout.next
        }
    }

    // MARK: - 内容

    @ViewBuilder
    private var tabContent: some View {
        switch tab {
        case .media:
            mediaContent
        case .files:
            filesContent
        case .links:
            linksContent
        }
    }

    @ViewBuilder
    private var mediaContent: some View {
        if media.images.isEmpty {
            mediaEmptyState
        } else if layout == .grid {
            mediaGrid
        } else {
            mediaList
        }
    }

    private var mediaGrid: some View {
        let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                mediaSectionTitle("已加载媒体")
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(media.images) { image in
                        Button {
                            openPreview(image)
                        } label: {
                            mediaGridCell(image)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(image.title)
                        .accessibilityValue(image.subtitle)
                        .accessibilityHint("轻点预览图片")
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 16)
        }
        .scrollIndicators(.hidden)
    }

    private var mediaList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                mediaSectionTitle("已加载媒体")
                    .padding(.bottom, 4)
                ForEach(Array(media.images.enumerated()), id: \.element.id) { index, image in
                    Button {
                        openPreview(image)
                    } label: {
                        mediaListRow(image)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(image.title)
                    .accessibilityValue(image.subtitle)
                    .accessibilityHint("轻点预览图片")
                    if index < media.images.count - 1 {
                        Rectangle()
                            .fill(HMColor.hairline.opacity(0.65))
                            .frame(height: 0.5)
                            .padding(.leading, 64)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 16)
        }
        .scrollIndicators(.hidden)
    }

    private func mediaSectionTitle(_ text: String) -> some View {
        return Text(text)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(HMColor.textSecondary)
            .padding(.horizontal, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func mediaGridCell(_ image: SessionMediaImage) -> some View {
        return Color.clear
            .aspectRatio(1, contentMode: .fit)
            .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05))
            .overlay {
                if let uiImage = HMAttachmentThumbnail.image(for: image.data, maxPixelSize: 560) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(HMColor.textTertiary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(HMColor.hairline.opacity(0.7), lineWidth: 0.6)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func mediaListRow(_ image: SessionMediaImage) -> some View {
        return HStack(spacing: 12) {
            mediaThumbnail(image, side: 52, corner: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(image.title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(HMColor.textPrimary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.leading)
                Text(image.subtitle)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(HMColor.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(HMColor.textTertiary)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func mediaThumbnail(_ image: SessionMediaImage, side: CGFloat, corner: CGFloat) -> some View {
        return ZStack {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05))
            if let uiImage = HMAttachmentThumbnail.image(for: image.data, maxPixelSize: 240) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(HMColor.textTertiary)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(HMColor.hairline.opacity(0.7), lineWidth: 0.5)
        )
        .accessibilityHidden(true)
    }

    private var mediaEmptyState: some View {
        ScrollView {
            emptyCard(title: "暂无已加载媒体",
                      symbol: "photo.on.rectangle",
                      detail: media.isRemote && media.remoteUnavailableImageCount > 0
                        ? "该远程会话还有 \(media.remoteUnavailableImageCount) 个图片尚未加载或不可用；这里只显示当前已加载的真实图片。"
                        : "当前已加载消息中还没有可显示的图片。")
                .padding(16)
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder
    private var filesContent: some View {
        if fileEntries.isEmpty {
            ScrollView {
                emptyCard(title: "暂无已加载文件",
                          symbol: "doc",
                          detail: "当前已加载消息中还没有可显示的交付文件或文件改动记录。")
                    .padding(16)
            }
            .scrollIndicators(.hidden)
        } else {
            ScrollView {
                ArtifactFileCard(title: "文件（\(fileEntries.count)）",
                                 entries: fileEntries,
                                 remoteInfoLoader: media.isRemote ? remoteInfoLoader : nil,
                                 remoteDownloader: media.isRemote ? remoteDownloader : nil)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)
        }
    }

    @ViewBuilder
    private var linksContent: some View {
        if media.links.isEmpty {
            ScrollView {
                emptyCard(title: "暂无已加载链接",
                          symbol: "link",
                          detail: "当前已加载消息中没有 http/https 链接。")
                    .padding(16)
            }
            .scrollIndicators(.hidden)
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(media.links.enumerated()), id: \.element.id) { index, link in
                        linkRow(link)
                        if index < media.links.count - 1 {
                            Rectangle()
                                .fill(HMColor.hairline.opacity(0.65))
                                .frame(height: 0.5)
                                .padding(.leading, 46)
                        }
                    }
                }
                .padding(.vertical, 4)
                .background(cardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func emptyCard(title: String, symbol: String, detail: String) -> some View {
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
            }
            Text(detail)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func linkRow(_ link: SessionMediaLink) -> some View {
        if let url = link.url {
            Link(destination: url) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "link")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(HMColor.accent)
                        .frame(width: 26, height: 26)
                        .background(HMColor.accentSoft, in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(url.host ?? link.urlString)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(HMColor.textPrimary)
                            .lineLimit(1)
                        Text(link.urlString)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(HMColor.textSecondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(HMColor.textTertiary)
                        .padding(.top, 4)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button {
                    HMHaptics.tap()
                    UIPasteboard.general.string = link.urlString
                } label: {
                    Label("复制链接", systemImage: "doc.on.doc")
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("链接，\(link.urlString)")
            .accessibilityHint("用系统浏览器打开")
            .accessibilityAddTraits(.isLink)
        } else {
            Text(link.urlString)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .textSelection(.enabled)
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(HMColor.hairline.opacity(0.65))
                .frame(height: 0.5)
            Text("仅显示已加载消息中的媒体、文件与链接；更早消息尚未加载或搜索")
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(HMColor.textTertiary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("仅显示已加载消息中的媒体、文件与链接；更早消息尚未加载或搜索")
        }
    }

    private func openPreview(_ image: SessionMediaImage) {
        HMHaptics.tap()
        previewItem = ChatImagePreviewItem(data: image.data, name: image.name)
    }
}
