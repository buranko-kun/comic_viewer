import SwiftUI

/// Recycled AppKit cells host separate SwiftUI trees. Pass the originating
/// library and router explicitly so actions always target the displayed book.
struct LibraryComicMenu: View {
    let comic: Comic
    let localOnly: Bool
    let library: LibraryModel
    let router: AppRouter
    let downloads: DownloadManager
    @Bindable var dialogs: LibraryDialogState
    private var fileActions: LibraryFileActions { LibraryFileActions(library: library) }

    var body: some View {
        Button(comic.progress == nil ? "Read" : "Continue Reading") {
            router.openComic(comic, origin: localOnly ? .local : router.path.isEmpty ? .home : .library(path: router.path))
        }
        Button("Comic Details…") { dialogs.metadataComic = comic }
        Divider()
        AddToCollectionMenu(item: CollectionItem(library: comic), pendingNew: $dialogs.pendingNewCollectionItem)
        if !comic.isRemote {
            AddToReadingListMenu(entry: ReadingListEntry(title: comic.title, comicPath: comic.url.path))
        }
        Divider()
        Menu("Reading") {
            ComicFormatMenu(comicKey: comic.readingKey)
            if comic.progress != nil { Button("Reset Reading…") { dialogs.pendingReset = comic } }
        }
        let parent = comic.url.deletingLastPathComponent().standardizedFileURL
        if comic.url.isFileURL, LibraryIssueNavigation.isSeriesFolder(parent, roots: library.folders) {
            Menu("Series") { ComicSeriesFormatMenu(folder: parent) }
        }
        if !comic.isRemote {
            Menu("Organize") {
                Button("Rename…") { fileActions.rename(comic.url) }
                Button("Move to Folder…") { fileActions.moveToFolder(comic.url) }
                #if ENABLE_TORRENTS
                Button("Create Torrent…") { dialogs.pendingTorrentSource = comic.url }
                #endif
            }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([comic.url]) }
        }
        Divider()
        if let entry = downloads.offlineStore.displayEntry(for: comic.url) {
            Button("Remove offline copy", role: .destructive) { downloads.removeOffline(entry) }
        }
        Button("Delete…", role: .destructive) { dialogs.pendingDelete = comic }
    }
}
