import SwiftUI
import AppKit
import CoreGraphics

struct NewReadingListSheet: View {
    @Environment(CollectionStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(AppRouter.self) private var router
    @State private var name = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New reading list").font(.title3.bold())
            TextField("Name", text: $name).textFieldStyle(.roundedBorder)
            Text("Mix comics and chapters in your own reading order.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Create") {
                    let id = store.create(name: name, readingOrder: [])
                    guard !id.isEmpty else { return }
                    router.selectedCollection = id
                    dismiss()
                }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 420)
    }
}

struct ReadingListDetail: View {
    @Environment(CollectionStore.self) private var store
    let collection: Collection
    @Environment(AppRouter.self) private var router
    @State private var editing: ReadingListEntry?
    @State private var openTask: Task<Void, Never>?
    @State private var openingID: String?
    @State private var error: String?
    @State private var pageRanges: [String: Range<Int>] = [:]
    private var entries: [ReadingListEntry] { collection.readingOrder ?? [] }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack {
                        Text("\(entries.filter(\.completed).count) of \(entries.count) stories completed")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if let next = entries.first(where: { !$0.completed }) {
                            Button("Read next") { open(next) }.pointingHandCursor()
                        }
                        Button { editing = ReadingListEntry(title: "") } label: {
                            Label("Add story", systemImage: "plus")
                        }.pointingHandCursor()
                    }
                    if openingID != nil {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("Opening story…")
                            Button("Cancel") { openTask?.cancel(); openingID = nil }
                        }
                    }
                    LazyVGrid(columns: GridStyle.columns(geometry.size.width), alignment: .leading,
                              spacing: GridStyle.rowSpacing) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            ReadingListEntryCard(entry: entry,
                                                 pageRange: pageRanges[entry.id],
                                                 action: { entry.comicPath == nil ? (editing = entry) : open(entry) },
                                                 edit: { editing = entry })
                            .contextMenu {
                                Section {
                                    Button("Read") { open(entry) }.disabled(entry.comicPath == nil)
                                    if let path = entry.comicPath { ComicFormatMenu(comicKey: CentralStore.key(for: URL(fileURLWithPath: path))) }
                                }
                                Section("Organize") {
                                    Button("Edit…") { editing = entry }
                                    Button(entry.completed ? "Mark unread" : "Mark completed") { toggleComplete(entry) }
                                    Button("Move up") { move(index, by: -1) }.disabled(index == 0)
                                    Button("Move down") { move(index, by: 1) }.disabled(index == entries.count - 1)
                                    Button("Remove from list", role: .destructive) {
                                        store.setReadingOrder(entries.filter { $0.id != entry.id }, in: collection.id)
                                    }
                                }
                            }
                        }
                    }
                    if entries.isEmpty { Text("Add your first comic or chapter.").foregroundStyle(.secondary) }
                }.padding(.horizontal, GridStyle.hPadding).padding(.vertical, 24)
            }
            .preservingVerticalScrollPosition("collections:reading-list:\(collection.id)")
        }
        .sheet(item: $editing) { entry in
            ReadingListEntryEditor(entry: entry) { updated in
                var order = store.collection(collection.id)?.readingOrder ?? []
                if let i = order.firstIndex(where: { $0.id == updated.id }) { order[i] = updated }
                else { order.append(updated) }
                store.setReadingOrder(order, in: collection.id)
            }
        }
        .alert("Couldn’t open story", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
        .onDisappear { openTask?.cancel() }
        .task(id: entries) {
            let ranges = await ReadingListSupport.pageRanges(for: entries)
            guard !Task.isCancelled else { return }
            pageRanges = ranges
        }
    }

    private func open(_ entry: ReadingListEntry) {
        openTask?.cancel()
        openingID = entry.id
        openTask = Task { @MainActor in
            do { try await router.openReadingListEntry(collectionID: collection.id, entryID: entry.id) }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            if !Task.isCancelled { openingID = nil }
        }
    }
    private func toggleComplete(_ entry: ReadingListEntry) {
        var order = entries
        guard let i = order.firstIndex(where: { $0.id == entry.id }) else { return }
        order[i].completed.toggle()
        if !order[i].completed { order[i].lastIndex = nil; order[i].resumePageKey = nil }
        store.setReadingOrder(order, in: collection.id)
    }
    private func move(_ index: Int, by delta: Int) {
        var order = entries
        guard order.indices.contains(index + delta) else { return }
        order.swapAt(index, index + delta)
        store.setReadingOrder(order, in: collection.id)
    }
}

private struct ReadingListEntryCard: View {
    let entry: ReadingListEntry
    let pageRange: Range<Int>?
    let action: () -> Void
    let edit: () -> Void
    @Environment(LibraryModel.self) private var library
    @State private var image: CGImage?
    @State private var loaded = false
    @AppStorage("cards.showChapterPageCount") private var showPageCount = true

    private var progress: Double? {
        if entry.completed { return 1 }
        guard let range = pageRange, let index = entry.lastIndex, range.contains(index) else { return nil }
        return Double(index - range.lowerBound + 1) / Double(range.count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: action) {
                CoverTile {
                    if let image {
                        CroppedCoverImage(image: image, comicKey: entry.comicPath.map { CentralStore.key(for: URL(fileURLWithPath: $0)) })
                    } else {
                        ZStack {
                            Color.white.opacity(entry.comicPath == nil ? 0.14 : 0.03)
                            if !loaded && entry.comicPath != nil { ProgressView().controlSize(.small) }
                            else {
                                Image(systemName: entry.comicPath == nil ? "bookmark.slash" : "book.closed")
                                    .font(.system(size: 36)).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }.buttonStyle(.plain)
            .overlay(alignment: .bottom) {
                if let progress {
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.white.opacity(0.25))
                            Rectangle().fill(.red).frame(width: geometry.size.width * min(1, max(0, progress)))
                        }
                    }.frame(height: 3)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: GridStyle.corner))
            .overlay(alignment: .topTrailing) {
                Button(action: edit) { CardCornerBadge(symbol: "pencil") }
                    .buttonStyle(.plain).pointingHandCursor().help("Edit story")
            }
            Button(action: action) {
                Text("\(Text(entry.title))\(Text(showPageCount ? (pageRange.map { " (\($0.count)p)" } ?? "") : "").foregroundColor(.white.opacity(0.55)))")
                    .font(.callout.weight(.medium)).lineLimit(2, reservesSpace: true).cardCaptionAlignment()
            }.buttonStyle(.plain)
        }
        .pointingHandCursor()
        .help(entry.comicPath == nil ? "Needs chapter" : entry.title)
        .task(id: (entry.comicPath ?? "") + "|" + (entry.chapterKey ?? "") + "|\(library.coverRevision)") {
            image = nil
            loaded = false
            guard let path = entry.comicPath else { loaded = true; return }
            let source = URL(fileURLWithPath: path)
            let url: URL?
            if ArchiveExtractor.isArchive(source) {
                if let key = entry.chapterKey {
                    url = await ArchiveCover.chapterThumbnail(for: source, entry: key)
                } else { url = await ArchiveCover.make(for: source) }
            } else if let key = entry.chapterKey {
                let pages = await FileScanner.coverPages(in: source)
                url = ReadingListSupport.pageIndex(for: key, in: pages).map { pages[$0] }
            } else {
                url = await FileScanner.coverPages(in: source).first
            }
            guard !Task.isCancelled else { return }
            if let url {
                let result = await ThumbnailCache.shared.thumbnail(for: url, maxPixel: 500)
                guard !Task.isCancelled else { return }
                image = result
            }
            guard !Task.isCancelled else { return }
            loaded = true
        }
    }
}

private struct ReadingListEntryEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryModel.self) private var library
    @State var entry: ReadingListEntry
    let onSave: (ReadingListEntry) -> Void
    @State private var chapters: [ChapterRef] = []
    @State private var loading = false
    @State private var sourceFilter = ""
    private var candidates: [Comic] {
        library.comics.filter { !$0.isRemote && (sourceFilter.isEmpty || $0.title.localizedStandardContains(sourceFilter) || $0.url.path == entry.comicPath) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
    private func key(_ chapter: ChapterRef) -> String {
        if !chapter.key.isEmpty { return chapter.key }
        guard let path = entry.comicPath else { return chapter.url.lastPathComponent }
        return ArchiveExtractor.isArchive(URL(fileURLWithPath: path))
            ? chapter.url.lastPathComponent
            : LibraryModel.chapterKey(chapter.url, folder: URL(fileURLWithPath: path))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Edit story").font(.title3.bold())
            TextField("Story name", text: $entry.title).textFieldStyle(.roundedBorder)
            TextField("Release year", text: $entry.year).textFieldStyle(.roundedBorder)
            TextField("Series (optional)", text: Binding(get: { entry.series ?? "" }, set: { entry.series = $0.isEmpty ? nil : $0 }))
                .textFieldStyle(.roundedBorder)
            TextField("Filter comics", text: $sourceFilter).textFieldStyle(.roundedBorder)
            Picker("Comic", selection: Binding(get: { entry.comicPath ?? "" }, set: { entry.comicPath = $0.isEmpty ? nil : $0; entry.chapterKey = nil; entry.endChapterKey = nil; entry.resumePageKey = nil; entry.lastIndex = nil })) {
                Text("Not linked yet").tag("")
                ForEach(candidates) { comic in Text(comic.title).tag(comic.url.path) }
                if let path = entry.comicPath, !candidates.contains(where: { $0.url.path == path }) {
                    Text(URL(fileURLWithPath: path).lastPathComponent).tag(path)
                }
            }
            if loading { ProgressView("Loading chapters…").controlSize(.small) }
            if entry.comicPath != nil {
                Picker("Start", selection: Binding(get: { entry.chapterKey ?? "" }, set: { entry.chapterKey = $0.isEmpty ? nil : $0; entry.resumePageKey = nil; entry.lastIndex = nil })) {
                    Text("Whole comic").tag("")
                    ForEach(chapters) { chapter in Text(chapter.label).tag(key(chapter)) }
                    if let key = entry.chapterKey, !chapters.contains(where: { self.key($0) == key }) { Text("Missing chapter: \(key)").tag(key) }
                }
                Picker("End", selection: Binding(get: { entry.endChapterKey ?? "" }, set: { entry.endChapterKey = $0.isEmpty ? nil : $0 })) {
                    Text(entry.chapterKey == nil ? "End of comic" : "Next chapter boundary").tag("")
                    ForEach(chapters) { chapter in Text("Before \(chapter.label)").tag(key(chapter)) }
                }
            }
            Text("You can save an unlinked story and connect it later. The list keeps its custom order.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save") { onSave(entry); dismiss() }
                    .disabled(entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || loading)
                    .keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 540)
        .task(id: entry.comicPath) {
            chapters = []
            guard let path = entry.comicPath else { loading = false; return }
            loading = true
            let resolved = await library.resolveChapters(of: ReadingListSupport.comic(at: path, library: library))
            guard !Task.isCancelled else { return }
            chapters = resolved
            loading = false
        }
    }
}
