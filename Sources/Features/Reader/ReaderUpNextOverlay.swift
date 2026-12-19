import SwiftUI

/// A reading list owns its transitions. Otherwise the last page can lead to another
/// issue, and the page before a chapter marker can lead to that chapter.
struct ReaderUpNextOverlay: View {
    let navigation: ReaderIssueNavigator
    let showChapterGrid: Bool
    let thumbCache: ThumbnailCache

    private var model: AppModel { navigation.model }
    private var router: AppRouter { navigation.router }

    var body: some View {
        if let session = router.readingListSession {
            if model.index >= session.bounds.upperBound - 1, let next = router.nextReadingListEntry {
                bottomTrailing {
                    Button { navigation.openAdjacentReadingListStory(offset: 1) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Up Next · Reading list").font(.caption).foregroundStyle(.secondary)
                            Text(next.title).font(.headline).lineLimit(2)
                            Text([next.year, next.series ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                            Label(next.comicPath == nil ? "Needs chapter" : "Continue", systemImage: "chevron.right")
                                .font(.caption.weight(.semibold))
                        }
                        .padding(16).frame(width: 300, alignment: .leading)
                        .background(.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 14))
                        .overlay { RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.12), lineWidth: 1) }
                    }.buttonStyle(.plain).pointingHandCursor()
                }
            }
        } else if let issue = navigation.upNextIssue {
            bottomTrailing {
                ReaderContinuationCard(target: .local(issue), cache: thumbCache, title: issue.title,
                                       subtitle: "Next issue in \(issue.series)", comicKey: issue.readingKey) {
                    router.openNextIssue(issue)
                }
            }
        } else if let issue = navigation.upNextRemoteIssue {
            bottomTrailing {
                ReaderContinuationCard(target: .remote(issue), cache: thumbCache, title: issue.title,
                                       subtitle: "Next issue in \(issue.series ?? issue.title)", comicKey: issue.readingKey) {
                    navigation.openAdjacentRemoteIssue(issue, startIndex: 0)
                }
            }
        } else if model.current != nil, !showChapterGrid, !router.showShortcuts {
            let entries = model.chapterEntries
            if let index = ReaderTimelinePosition.nextChapter(at: model.index, markers: entries.map(\.index)) {
                let next = entries[index]
                bottomTrailing {
                    ReaderContinuationCard(target: .chapter(next.url), cache: thumbCache, title: next.name,
                                           subtitle: "Chapter \(next.ordinal)  •  p.\(next.page)", comicKey: model.currentComicKey) {
                        model.jumpToChapter(orderedIndex: next.ordinal - 1)
                    }
                }
            }
        }
    }

    private func bottomTrailing<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack {
            Spacer()
            HStack { Spacer(); content() }
                .padding(.trailing, 58)
                .padding(.bottom, 78)
        }
    }
}

private enum ReaderContinuation: Hashable {
    case chapter(URL)
    case local(Comic)
    case remote(RemoteComic)

    var isChapter: Bool {
        if case .chapter = self { return true }
        return false
    }

    @MainActor
    func coverURL() async -> URL? {
        switch self {
        case .chapter(let page): return page
        case .local(let comic):
            if let cover = comic.coverURL { return cover }
            guard comic.isArchive else { return nil }
            return await ArchiveCover.make(for: comic.url)
        case .remote(let comic):
            if let sourceID = comic.sourceID,
               let plugin = SourcePluginStore.shared.plugin(id: sourceID), plugin.enabled,
               let resource = try? await SourcePluginRuntime.shared.issueCover(for: plugin, comic: comic) {
                return PluginResourceRegistry.shared.boundURL(for: resource)
            }
            return comic.coverRequest.map { PluginResourceRegistry.shared.boundURL(for: $0) } ?? comic.coverURL
        }
    }
}

private struct ReaderContinuationCard: View {
    let target: ReaderContinuation
    let cache: ThumbnailCache
    let title: String
    let subtitle: String
    let comicKey: String?
    let action: () -> Void
    @State private var thumbnail: CGImage?

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Group {
                    if let thumbnail {
                        CroppedCoverImage(image: thumbnail, comicKey: comicKey)
                    } else {
                        Image(systemName: target.isChapter ? "bookmark.fill" : "book.closed.fill")
                            .font(.title3).foregroundStyle(.white.opacity(0.45))
                    }
                }
                .frame(width: 52, height: 74)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Up Next").font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.55)).textCase(.uppercase)
                    Text(title).font(.headline).foregroundStyle(.white).lineLimit(2)
                    Text(subtitle).font(.caption).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                    Label("Continue", systemImage: "chevron.right").font(.caption.weight(.semibold))
                        .foregroundStyle(.white).padding(.top, 2)
                }
                Image(systemName: "chevron.right").font(.body.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.45)).padding(.leading, 2)
            }
            .padding(14)
            .frame(width: target.isChapter ? 330 : 350, alignment: .leading)
            .background(.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.12), lineWidth: 1) }
            .shadow(radius: 18)
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .task(id: target) {
            thumbnail = nil
            guard let url = await target.coverURL(), !Task.isCancelled else { return }
            let image = await cache.thumbnail(for: url, maxPixel: 240)
            guard !Task.isCancelled else { return }
            thumbnail = image
        }
    }
}
