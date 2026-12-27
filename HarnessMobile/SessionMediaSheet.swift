import Foundation
import SwiftUI
import UIKit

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
    let files: [SessionMediaFile]
    let links: [SessionMediaLink]

    static let empty = SessionMediaSnapshot(isRemote: false, files: [], links: [])

    init(isRemote: Bool, files: [SessionMediaFile], links: [SessionMediaLink]) {
        self.isRemote = isRemote
        self.files = files
        self.links = links
    }

    init(messages: [ChatMessage], isRemote: Bool) {
        var files: [SessionMediaFile] = []
        var seenPaths = Set<String>()
        var links: [SessionMediaLink] = []
        var seenLinks = Set<String>()

        func appendFile(path rawPath: String, description: String?, added: Int?, removed: Int?) {
            let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty, seenPaths.insert(path).inserted else { return }
            files.append(SessionMediaFile(id: "media-file-\(path)",
                                          path: path,
                                          description: description,
                                          added: added,
                                          removed: removed))
        }

        let regex = try? NSRegularExpression(pattern: "https?://[^\\s<>\"']+",
                                             options: [.caseInsensitive])
        let trailingPunctuation = CharacterSet(charactersIn: ".,;:!?，。；：！？")
        let trailingBrackets = CharacterSet(charactersIn: ")]}>）】》")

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
            let text = message.text
            guard !text.isEmpty, let regex else { continue }
            let ns = text as NSString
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
                      let host = url.host, !host.isEmpty else { continue }
                guard seenLinks.insert(candidate).inserted else { continue }
                links.append(SessionMediaLink(urlString: candidate))
            }
        }
        self.init(isRemote: isRemote, files: files, links: links)
    }

    var isEmpty: Bool { files.isEmpty && links.isEmpty }
}

/// 会话「媒体」二级 Sheet：真实已加载文件（复用 ArtifactFileCard 的 QuickLook / 分享 / 复制）与真实链接（系统打开）。
struct SessionMediaSheet: View {
    let media: SessionMediaSnapshot
    var remoteInfoLoader: ArtifactRemoteInfoLoader? = nil
    var remoteDownloader: ArtifactRemoteDownloader? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var cardFill: AnyShapeStyle {
        switch (colorScheme, colorSchemeContrast) {
        case (.dark, .increased): return AnyShapeStyle(.fill.tertiary)
        case (.dark, _): return AnyShapeStyle(.fill.quaternary)
        case (_, .increased): return AnyShapeStyle(Color.primary.opacity(0.1))
        default: return AnyShapeStyle(Color.primary.opacity(0.05))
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
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if media.isEmpty {
                        emptyState
                    } else {
                        if !fileEntries.isEmpty {
                            ArtifactFileCard(title: "文件（\(fileEntries.count)）",
                                             entries: fileEntries,
                                             remoteInfoLoader: media.isRemote ? remoteInfoLoader : nil,
                                             remoteDownloader: media.isRemote ? remoteDownloader : nil)
                        }
                        if !media.links.isEmpty {
                            linksCard
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 24)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle("文件与链接")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        HMHaptics.tap()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("关闭文件与链接")
                }
            }
        }
        .tint(HMColor.accent)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(.regularMaterial)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                Image(systemName: "paperclip")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                Text("暂无文件或链接")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(HMColor.textPrimary)
            }
            Text("这里只显示当前会话已加载消息中的真实文件与 http/https 链接；不会编造文件或额外扫描电脑端。")
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(HMColor.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var linksCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("链接")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(HMColor.textSecondary)
                Spacer(minLength: 6)
                Text("\(media.links.count)")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(HMColor.textTertiary)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 6)

            ForEach(media.links.indices, id: \.self) { index in
                if index > 0 {
                    HMDivider(leadingInset: 46)
                }
                linkRow(media.links[index])
            }
        }
        .padding(.bottom, 4)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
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
}
