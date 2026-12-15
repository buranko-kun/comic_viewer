import SwiftUI

struct LibraryBrowseView: View {
    let dir: String?
    let title: String
    var body: some View {
        NavigationStack { LibraryLevelView(dir: dir, title: title).mobileDestinations() }
    }
}

private enum MobileLibraryOrder: String, CaseIterable, Identifiable {
    case title = "Title A–Z", reverseTitle = "Title Z–A", progress = "Reading progress"
    var id: String { rawValue }
}

private struct LibraryLevelView: View {
    let dir: String?
    let title: String
    @Environment(ServerConnection.self) private var connection
    @State private var level: LibraryLevel?
    @State private var error: String?
    @State private var loading = false
    @State private var query = ""
    @State private var order = MobileLibraryOrder.title
    private var isOnline: Bool { dir?.hasPrefix("online-") == true }
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 300 : 145,
                            maximum: dynamicTypeSize.isAccessibilitySize ? 550 : 230), spacing: 16, alignment: .top)]
    }

    private func matches(_ text: String) -> Bool {
        query.isEmpty || text.localizedStandardContains(query.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    private var groups: [GroupSummary] {
        (level?.groups ?? []).filter { matches($0.name) }.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
    private var comics: [ComicSummary] {
        (level?.comics ?? []).map { connection.withCurrentProgress($0) }.filter { matches($0.title) }.sorted { a, b in
            if order == .progress, a.readingFraction != b.readingFraction { return a.readingFraction > b.readingFraction }
            let comparison = a.title.localizedStandardCompare(b.title)
            return order == .reverseTitle ? comparison == .orderedDescending : comparison == .orderedAscending
        }
    }
    private var continuing: [ComicSummary] {
        comics.filter { $0.readingFraction > 0 && $0.readingFraction < 1 }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if let level {
                    HStack(spacing: 8) {
                        Circle().fill(MobileStyle.accent).frame(width: 6, height: 6)
                        Text(summary(level)).font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                    }
                    if let error { MobileLoadError(message: error) { Task { await load() } } }
                    if query.isEmpty, !continuing.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("Continue reading").font(.title3.weight(.bold))
                            ScrollView(.horizontal) {
                                LazyHStack(spacing: 12) {
                                    ForEach(Array(continuing.prefix(8))) { comic in
                                        NavigationLink(value: MobileDestination.comic(comic)) { ResumeCard(comic: comic) }
                                            .buttonStyle(.plain)
                                    }
                                }
                            }
                            .scrollIndicators(.hidden)
                        }
                    }
                    if !groups.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("Folders").font(.title3.weight(.bold))
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                                ForEach(groups) { group in
                                    NavigationLink(value: MobileDestination.folder(id: group.id, title: group.name)) {
                                        FolderTile(group: group)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    if !comics.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                Text("Comics").font(.title3.weight(.bold))
                                Spacer()
                                Menu {
                                    Picker("Sort comics", selection: $order) {
                                        ForEach(MobileLibraryOrder.allCases) { Text($0.rawValue).tag($0) }
                                    }
                                } label: {
                                    if dynamicTypeSize.isAccessibilitySize {
                                        Image(systemName: "arrow.up.arrow.down").frame(width: 44, height: 44)
                                    } else { Label("Sort", systemImage: "arrow.up.arrow.down").font(.subheadline) }
                                }.accessibilityLabel("Sort comics")
                            }
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                                ForEach(comics) { comic in
                                    NavigationLink(value: comic.opensCatalog == true ? MobileDestination.folder(id: comic.id, title: comic.title) : .comic(comic)) { ComicTile(comic: comic) }
                                        .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    if groups.isEmpty && comics.isEmpty {
                        if query.isEmpty {
                            ContentUnavailableView("No comics here yet", systemImage: "books.vertical",
                                description: Text("Add comics to this folder on your Mac, then pull down to refresh."))
                        } else { ContentUnavailableView.search(text: query) }
                    }
                } else if let error {
                    ContentUnavailableView {
                        Label(isOnline ? "Couldn't load issues" : "Couldn't load your library",
                              systemImage: isOnline ? "exclamationmark.triangle" : "wifi.exclamationmark")
                    } description: { Text(error) } actions: {
                        Button("Try again") { Task { await load() } }.buttonStyle(.borderedProminent)
                    }
                } else {
                    ProgressView(isOnline ? "Loading issues…" : "Loading your library…").frame(maxWidth: .infinity).padding(.top, 80)
                }
            }
            .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 28)
            .frame(maxWidth: 1100).frame(maxWidth: .infinity)
        }
        .background(MobileStyle.background.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(dir == nil ? .large : .inline)
        .searchable(text: $query, prompt: "Search this folder")
        .toolbar { ToolbarItem(placement: .topBarTrailing) { MobileConnectionButton() } }
        .refreshable { await load() }
        .task(id: dir) { if level == nil { await load() } }
    }

    private func summary(_ level: LibraryLevel) -> String {
        let folders = "\(level.groups.count) folder\(level.groups.count == 1 ? "" : "s")"
        let books = "\(level.comics.count) comic\(level.comics.count == 1 ? "" : "s")"
        if level.groups.isEmpty { return books }
        if level.comics.isEmpty { return folders }
        return folders + " · " + books
    }
    private func load() async {
        guard !loading, let client = connection.client else { return }
        loading = true
        defer { loading = false }
        do {
            var response = try await client.library(dir: dir)
            while response.scanning == true, response.groups.isEmpty, response.comics.isEmpty {
                try await Task.sleep(for: .seconds(1))
                try Task.checkCancellation()
                response = try await client.library(dir: dir)
            }
            guard !Task.isCancelled else { return }
            connection.acceptServerProgress(response.comics)
            level = response; error = nil
        } catch {
            guard !Task.isCancelled else { return }
            self.error = (error as? ServerClient.ClientError)?.errorDescription ?? "Check that your Mac is awake and connected to the same Wi-Fi."
        }
    }
}

private struct FolderTile: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let group: GroupSummary
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "folder.fill").font(.title2).foregroundStyle(MobileStyle.accent.opacity(0.9))
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            VStack(alignment: .leading, spacing: 5) {
                Group {
                    if dynamicTypeSize.isAccessibilitySize { Text(group.name) }
                    else { Text(group.name).lineLimit(2, reservesSpace: true) }
                }.font(.subheadline.weight(.semibold))
                Text("\(group.count) comic\(group.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).mobilePanel()
        .accessibilityElement(children: .combine)
    }
}

struct MobileCoverImage: View {
    let url: URL?
    var symbol = "book.closed"
    var body: some View {
        Rectangle().fill(MobileStyle.surface)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                GeometryReader { bounds in
                    SharingImage(url: url) { phase in
                        switch phase {
                        case .success(let image): image.resizable().scaledToFill()
                        case .empty:
                            if url != nil { ProgressView().tint(.secondary) }
                            else { Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary) }
                        default: Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: bounds.size.width, height: bounds.size.height, alignment: .trailing)
                    .contentShape(Rectangle()).clipped()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(MobileStyle.edge))
            .accessibilityHidden(true)
    }
}

private struct ComicTile: View {
    let comic: ComicSummary
    @Environment(ServerConnection.self) private var connection
    private var current: ComicSummary { connection.withCurrentProgress(comic) }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            MobileCoverImage(url: connection.client?.thumbURL(comicId: comic.id))
                .overlay(alignment: .bottom) {
                    if current.readingFraction > 0 {
                        GeometryReader { bounds in
                            Rectangle().fill(MobileStyle.accent).frame(width: bounds.size.width * current.readingFraction)
                        }
                        .frame(height: 3).clipShape(Capsule()).padding(.horizontal, 7).padding(.bottom, 7)
                    }
                }
            Text(comic.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                .lineLimit(2, reservesSpace: true)
            Text(current.readingLabel).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ResumeCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let comic: ComicSummary
    @Environment(ServerConnection.self) private var connection
    private var current: ComicSummary { connection.withCurrentProgress(comic) }
    var body: some View {
        HStack(spacing: 14) {
            MobileCoverImage(url: connection.client?.thumbURL(comicId: comic.id)).frame(width: 70)
            VStack(alignment: .leading, spacing: 9) {
                Text(comic.title).font(.subheadline.weight(.semibold)).lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                Text(current.readingLabel).font(.caption).foregroundStyle(.secondary)
                ProgressView(value: current.readingFraction).tint(MobileStyle.accent)
            }
            .frame(width: dynamicTypeSize.isAccessibilitySize ? 240 : 155, alignment: .leading)
        }
        .padding(12).background(MobileStyle.surface, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(MobileStyle.edge))
        .accessibilityElement(children: .combine)
    }
}

extension ComicSummary {
    var readingFraction: Double {
        guard let progress, progress.count > 0 else { return 0 }
        return min(1, max(0, Double(progress.index + 1) / Double(progress.count)))
    }
    var readingLabel: String {
        guard let progress, progress.count > 0 else {
            return pageCount > 0 ? "\(pageCount) pages" : "Not started"
        }
        if readingFraction >= 1 { return "Finished" }
        return "Page \(max(1, progress.index + 1)) of \(progress.count)"
    }
}

private struct MobileLoadError: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(message, systemImage: "wifi.exclamationmark").font(.subheadline).foregroundStyle(.secondary)
            Button("Try again", action: retry).font(.subheadline.weight(.semibold))
        }.frame(maxWidth: .infinity, alignment: .leading).mobilePanel()
    }
}

struct MobileCollectionsView: View {
    @Environment(ServerConnection.self) private var connection
    @State private var collections: [ServerCollection] = []
    @State private var loaded = false
    @State private var loading = false
    @State private var error: String?
    @State private var query = ""
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 300 : 145,
                            maximum: dynamicTypeSize.isAccessibilitySize ? 550 : 230), spacing: 16, alignment: .top)]
    }
    private var visible: [ServerCollection] {
        collections.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let error { MobileLoadError(message: error) { Task { await load() } } }
                    if !loaded && error == nil {
                        ProgressView("Loading collections…").frame(maxWidth: .infinity).padding(.top, 80)
                    } else if error != nil && collections.isEmpty {
                        EmptyView()
                    } else if visible.isEmpty {
                        if !query.isEmpty { ContentUnavailableView.search(text: query) }
                        else {
                            ContentUnavailableView("Your collections, together", systemImage: "rectangle.stack",
                                description: Text("Collections you create on your Mac appear here."))
                        }
                    } else {
                        Text("Curated on your Mac").font(.subheadline).foregroundStyle(.secondary)
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                            ForEach(visible) { collection in
                                NavigationLink(value: MobileDestination.collection(collection)) {
                                    VStack(alignment: .leading, spacing: 9) {
                                        MobileCoverImage(url: collection.items.first.flatMap { coverURL($0) }, symbol: "rectangle.stack")
                                        Text(collection.name).font(.subheadline.weight(.semibold)).lineLimit(2, reservesSpace: true)
                                        Text("\(collection.items.count) comics").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 28)
                .frame(maxWidth: 1100).frame(maxWidth: .infinity)
            }
            .background(MobileStyle.background.ignoresSafeArea())
            .navigationTitle("Collections")
            .searchable(text: $query, prompt: "Search collections")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { MobileConnectionButton() } }
            .refreshable { await load() }
            .task { if !loaded { await load() } }
            .mobileDestinations()
        }
    }
    private func coverURL(_ item: CollectionEntry) -> URL? { item.mobileCoverURL(client: connection.client) }
    private func load() async {
        guard !loading, let client = connection.client else { return }
        loading = true; defer { loading = false }
        do {
            let response = try await client.collections()
            guard !Task.isCancelled else { return }
            collections = response; loaded = true; error = nil
        } catch {
            guard !Task.isCancelled else { return }
            self.error = "Couldn't load collections from your Mac. Pull down to try again."
        }
    }
}

private struct MobileCollectionDetail: View {
    let collection: ServerCollection
    @Environment(ServerConnection.self) private var connection
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 300 : 145,
                            maximum: dynamicTypeSize.isAccessibilitySize ? 550 : 230), spacing: 16, alignment: .top)]
    }
    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                ForEach(collection.items) { entry in
                    if let id = entry.comicId {
                        NavigationLink(value: entry.opensCatalog == true ? MobileDestination.folder(id: id, title: entry.title)
                            : .comic(ComicSummary(id: id, title: entry.title, isArchive: entry.kind == "library", pageCount: 0, progress: nil))) {
                            entryCard(entry)
                        }.buttonStyle(.plain)
                    } else { entryCard(entry) }
                }
            }
            .padding(20).frame(maxWidth: 1100).frame(maxWidth: .infinity)
            if collection.items.isEmpty {
                ContentUnavailableView("No comics yet", systemImage: "rectangle.stack",
                    description: Text("Add comics to this collection on your Mac."))
            }
        }
        .background(MobileStyle.background.ignoresSafeArea())
        .navigationTitle(collection.name).navigationBarTitleDisplayMode(.inline)
    }
    private func entryCard(_ entry: CollectionEntry) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            MobileCoverImage(url: entry.mobileCoverURL(client: connection.client))
            Text(entry.title).font(.subheadline.weight(.medium)).lineLimit(2, reservesSpace: true)
            Text(entry.opensCatalog == true ? "Browse issues" : entry.comicId != nil ? "Read on iPhone" : "Source unavailable on your Mac")
                .font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private extension CollectionEntry {
    func mobileCoverURL(client: ServerClient?) -> URL? {
        if let comicId { return client?.thumbURL(comicId: comicId) }
        guard let cover, let url = URL(string: cover), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }
}

private enum MobileDestination: Hashable {
    case folder(id: String, title: String)
    case comic(ComicSummary)
    case collection(ServerCollection)
}

private extension View {
    func mobileDestinations() -> some View {
        navigationDestination(for: MobileDestination.self) { destination in
            switch destination {
            case .folder(let id, let title): LibraryLevelView(dir: id, title: title)
            case .comic(let comic): ReaderView(comic: comic)
            case .collection(let collection): MobileCollectionDetail(collection: collection)
            }
        }
    }
}
