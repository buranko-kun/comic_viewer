import SwiftUI
import AppKit
import CoreGraphics
import Observation

enum SavedSmartReadState: String, CaseIterable, Codable, Identifiable {
    case any, unread, inProgress, completed
    var id: String { rawValue }
    var title: String {
        switch self {
        case .any: "Any progress"
        case .unread: "Unread"
        case .inProgress: "In progress"
        case .completed: "Completed"
        }
    }
}

struct SavedSmartCollection: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var query = ""
    var readState: SavedSmartReadState = .any

    @MainActor func comics(in library: LibraryModel) -> [Comic] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return library.comics.filter { comic in
            guard !comic.isRemote else { return false }
            if !term.isEmpty && !comic.title.localizedStandardContains(term)
                && !comic.series.localizedStandardContains(term)
                && !(comic.tooltip?.localizedStandardContains(term) ?? false) { return false }
            switch readState {
            case .any: return true
            case .unread: return ReadingStatus.of(comic.progress) == .unread
            case .inProgress: return ReadingStatus.of(comic.progress) == .inProgress
            case .completed: return ReadingStatus.of(comic.progress) == .completed
            }
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}

@MainActor
@Observable
final class SavedSmartCollectionStore {
    static let shared = SavedSmartCollectionStore()
    private(set) var collections: [SavedSmartCollection] = []
    private(set) var revision = 0
    private let key = "savedSmartCollections.rules.v1"

    private init() { reload() }

    func reload() {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([SavedSmartCollection].self, from: data) else {
            collections = []
            return
        }
        collections = decoded
    }

    func save(_ collection: SavedSmartCollection) {
        if let index = collections.firstIndex(where: { $0.id == collection.id }) {
            collections[index] = collection
        } else { collections.append(collection) }
        persist()
    }

    func delete(_ id: String) {
        collections.removeAll { $0.id == id }
        persist()
    }

    func collection(_ id: String) -> SavedSmartCollection? { collections.first { $0.id == id } }

    private func persist() {
        if let data = try? JSONEncoder().encode(collections) { UserDefaults.standard.set(data, forKey: key) }
        revision &+= 1
    }
}

struct SmartCollectionRuleSheet: View {
    let existing: SavedSmartCollection?
    let onSave: (SavedSmartCollection) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var query: String
    @State private var readState: SavedSmartReadState

    init(existing: SavedSmartCollection? = nil, onSave: @escaping (SavedSmartCollection) -> Void) {
        self.existing = existing
        self.onSave = onSave
        _name = State(initialValue: existing?.name ?? "")
        _query = State(initialValue: existing?.query ?? "")
        _readState = State(initialValue: existing?.readState ?? .any)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(existing == nil ? "New Smart Collection" : "Edit Smart Collection")
                .font(.headline)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder)
            TextField("Title, series, or credits contains…", text: $query).textFieldStyle(.roundedBorder)
            Picker("Reading progress", selection: $readState) {
                ForEach(SavedSmartReadState.allCases) { state in Text(state.title).tag(state) }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") {
                    var saved = existing ?? SavedSmartCollection(name: name)
                    saved.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    saved.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
                    saved.readState = readState
                    onSave(saved)
                    dismiss()
                }.keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20).frame(width: 390).background(AppSurface()).preferredColorScheme(.dark)
    }
}

struct SavedSmartCollectionCard: View {
    let collection: SavedSmartCollection
    let comics: [Comic]
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 7) {
                CoverTile {
                    if let comic = comics.first {
                        CollectionCover(item: CollectionItem(library: comic))
                    } else {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                            .font(.system(size: 38)).foregroundStyle(.white.opacity(0.35))
                    }
                }
                Text(collection.name).font(.callout.weight(.medium)).lineLimit(2).cardCaptionAlignment()
                Text("\(comics.count) comics").font(.caption).foregroundStyle(.secondary).cardCaptionAlignment()
            }
        }.buttonStyle(.plain).pointingHandCursor()
    }
}

struct SavedSmartCollectionItemsView: View {
    let collection: SavedSmartCollection
    var query = ""
    @Environment(LibraryModel.self) private var library
    @Environment(AppRouter.self) private var router

    private var comics: [Comic] {
        collection.comics(in: library).filter {
            query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || $0.title.localizedStandardContains(query)
                || $0.series.localizedStandardContains(query)
        }
    }

    var body: some View {
        GeometryReader { geo in
            if comics.isEmpty {
                ContentUnavailableView("No matching comics", systemImage: "line.3.horizontal.decrease.circle",
                                       description: Text("Change this smart collection’s rules or add matching comics to your library."))
            } else {
                ScrollView {
                    LazyVGrid(columns: GridStyle.columns(geo.size.width), alignment: .leading, spacing: GridStyle.rowSpacing) {
                        ForEach(comics) { comic in
                            Button { router.openComic(comic, origin: .collections) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    CoverTile {
                                        if let cover = comic.coverURL {
                                            LocalComicCover(url: cover, archive: nil, comicKey: comic.readingKey)
                                        } else if comic.isArchive {
                                            LocalComicCover(url: nil, archive: comic.url, comicKey: comic.readingKey)
                                        } else { Image(systemName: "book.closed").font(.largeTitle) }
                                    }
                                    Text(comic.title).font(.callout.weight(.medium)).lineLimit(2, reservesSpace: true).cardCaptionAlignment()
                                }
                            }.buttonStyle(.plain).pointingHandCursor()
                                .contextMenu { Button("Read") { router.openComic(comic, origin: .collections) } }
                        }
                    }.padding(.horizontal, GridStyle.hPadding).padding(.vertical, 24)
                }.preservingVerticalScrollPosition("collections:smart:" + collection.id)
            }
        }
    }
}
