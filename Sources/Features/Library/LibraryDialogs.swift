import SwiftUI

@MainActor
@Observable
final class LibraryDialogState {
    var pendingNewCollectionItem: CollectionItem?
    var pendingDelete: Comic?
    var metadataComic: Comic?
    var choosingCover: LibraryGroup?
    var pendingDeleteFolder: LibraryGroup?
    var folderDeleteError: String?
    var pendingReset: Comic?
    var pendingResetFolder: LibraryGroup?
    var showBatchCollectionSheet = false
    var customizingHome = false
    #if ENABLE_TORRENTS
    var pendingTorrentSource: URL?
    #endif
}

struct LibraryDialogs: ViewModifier {
    @Environment(LibraryModel.self) private var library
    @Bindable var dialogs: LibraryDialogState
    let selection: LibraryGridSelection

    private var selectedLocalItems: [Comic] { library.comics.filter { selection.ids.contains($0.id) } }

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $dialogs.customizingHome) { HomeCustomizationView() }
            .sheet(isPresented: $dialogs.showBatchCollectionSheet) {
                NewCollectionSheet(item: nil, additionalItems: selectedLocalItems.map { CollectionItem(library: $0) })
            }
            .sheet(item: $dialogs.pendingNewCollectionItem) { NewCollectionSheet(item: $0) }
            .sheet(item: $dialogs.choosingCover) { group in
                CoverPickerSheet(title: group.name, candidates: [], apply: {
                    try library.setCustomCover($0, for: group.url)
                }, localFolder: group.url)
            }
            .sheet(item: $dialogs.pendingReset) { comic in
                ResetReadingSheet(title: comic.title) { removeChapters in
                    library.resetState(comic, removingChapters: removeChapters)
                }
            }
            .sheet(item: $dialogs.pendingResetFolder) { folder in
                ResetReadingSheet(title: folder.name, includesFolder: true) { removeChapters in
                    library.resetFolder(folder.url, removingChapters: removeChapters)
                }
            }
            .sheet(item: $dialogs.metadataComic) { comic in
                ComicDetailsView(comic: comic).preferredColorScheme(.dark)
            }
            .sheet(item: $dialogs.pendingDelete) { comic in
                DeleteComicSheet(comic: comic,
                                 onCancel: { dialogs.pendingDelete = nil },
                                 onDelete: { fromDisk in
                                     library.delete(comic, fromDisk: fromDisk)
                                     dialogs.pendingDelete = nil
                                 })
            }
            .sheet(item: $dialogs.pendingDeleteFolder) { group in
                DeleteFolderSheet(group: group, onCancel: { dialogs.pendingDeleteFolder = nil }) {
                    do {
                        try library.deleteFolder(group.url)
                        dialogs.pendingDeleteFolder = nil
                    } catch {
                        dialogs.pendingDeleteFolder = nil
                        dialogs.folderDeleteError = error.localizedDescription
                    }
                }
            }
            .alert("Couldn't delete folder", isPresented: Binding(
                get: { dialogs.folderDeleteError != nil },
                set: { if !$0 { dialogs.folderDeleteError = nil } }
            )) {
                Button("OK") { dialogs.folderDeleteError = nil }
            } message: {
                Text(dialogs.folderDeleteError ?? "")
            }
            #if ENABLE_TORRENTS
            .sheet(isPresented: Binding(
                get: { dialogs.pendingTorrentSource != nil },
                set: { if !$0 { dialogs.pendingTorrentSource = nil } }
            )) {
                if let source = dialogs.pendingTorrentSource {
                    CreateTorrentSheet(sourceURL: source)
                }
            }
            #endif
    }
}
