import SwiftUI

struct LibraryChapterGrid: View {
    @Environment(LibraryModel.self) private var library
    @Environment(AppRouter.self) private var router
    private let coverCache = ThumbnailCache.shared
    // Chapters of the currently opened comic, loaded async (archives need extraction).
    @State private var chapterRefs: [ChapterRef] = []
    @State private var loadingChapters = false
    // Chapter rename dialog (the chapter being renamed + working text).
    @State private var renamingChapter: ChapterRef?
    @State private var chapterRenameText = ""
    @State private var revision = 0
    let comic: Comic

    var body: some View {
        let chapters = chapterRefs
        let state = CentralStore.loadState(forKey: comic.readingKey)
        let currentIndex = state != nil ? state?.lastIndex : comic.progress.map { $0.page - 1 }
        let pageCount = state?.pageCount ?? max(comic.pageCount, comic.progress?.count ?? 0)
        return comicGrid(scrollKey: "library:chapters:\(comic.readingKey)") {
            ForEach(chapters) { ch in
                let end = chapters.first { $0.index > ch.index }?.index ?? pageCount
                ChapterCard(chapter: ch, comicKey: comic.readingKey, progress: ChapterReadingProgress(start: ch.index, end: end, currentIndex: currentIndex),
                            cache: coverCache) {
                    router.openChapter(in: comic,
                                       at: resumeTarget(for: ch, in: chapters, resume: currentIndex))
                }
                .contextMenu {
                    AddToReadingListMenu(entry: ReadingListEntry(title: ch.label, comicPath: comic.url.path, chapterKey: ch.key))
                    if ch.isManual {
                        Button("Rename…") { renamingChapter = ch; chapterRenameText = ch.label }
                        Button("Delete", role: .destructive) {
                            LibraryModel.deleteChapter(comicKey: comic.readingKey, key: ch.key)
                            revision &+= 1
                        }
                    }
                }
            }
        }
        .overlay(alignment: .top) { chapterToolbar }
        .overlay { if loadingChapters { ProgressView().controlSize(.large) } }
        .alert("Rename chapter", isPresented: Binding(
            get: { renamingChapter != nil },
            set: { if !$0 { renamingChapter = nil } })) {
            TextField("Name", text: $chapterRenameText)
            Button("Cancel", role: .cancel) { renamingChapter = nil }
            Button("Save") {
                if let ch = renamingChapter {
                    LibraryModel.renameChapter(comicKey: comic.readingKey,
                                               key: ch.key, to: chapterRenameText)
                    revision &+= 1
                }
                renamingChapter = nil
            }
        } message: {
            Text("Leave blank to reset to the default name.")
        }
        .task(id: revision) { await loadChapters() }
    }

    /// Load the selected comic's chapters (extracting the archive off-main if needed).
    private func loadChapters() async {
        loadingChapters = true
        let refs = await library.resolveChapters(of: comic)
        guard !Task.isCancelled, router.selectedComic?.id == comic.id else { return }   // still viewing it
        chapterRefs = refs
        loadingChapters = false
        await coverCache.preload(refs.map(\.url), maxPixel: 500)
    }

    /// Where opening `ch` should land: if your last-read page falls inside this chapter (from
    /// its start up to the next chapter's start), resume there; otherwise start at the chapter.
    private func resumeTarget(for ch: ChapterRef, in chapters: [ChapterRef], resume: Int?) -> Int {
        guard let r = resume, r >= ch.index else { return ch.index }
        let nextStart = chapters.first { $0.index > ch.index }?.index ?? Int.max
        return r < nextStart ? r : ch.index
    }

    private var chapterToolbar: some View {
        SectionToolbar {
            HStack(spacing: 10) {
                Button { router.closeComic() } label: { Image(systemName: "chevron.left") }
                    .help("Back to issues").pointingHandCursor()
                SectionHeading(title: comic.title, detail: "\(comic.chapterCount) chapters")
            }
        } search: { LibrarySearchField() } actions: {
            Button(comic.progress == nil ? "Read" : "Continue") { router.openComic(comic, origin: router.selectedComicOrigin) }
        }
    }

    private func comicGrid<Cards: View>(scrollKey: String, @ViewBuilder _ cards: @escaping () -> Cards) -> some View {
        GeometryReader { geo in
            ScrollView {
                LazyVGrid(columns: GridStyle.columns(geo.size.width), alignment: .leading, spacing: 24) {
                    cards()
                }
                .padding(.horizontal, GridStyle.hPadding)
                .padding(.top, 60)
                .padding(.bottom, 24)
            }
            .preservingVerticalScrollPosition(scrollKey)
        }
    }
}
