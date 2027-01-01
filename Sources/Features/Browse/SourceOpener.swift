import Foundation

/// Routes a source to the appropriate opener and keeps generic local-source handling separate
/// from archive extraction and remote opening.
@MainActor
final class SourceOpener {
    private let reader: ReaderSession
    private let archiveOpener: ArchiveOpener
    private let remoteOpener: RemoteOpener
    private var localOpeningTask: Task<Void, Never>?

    private static let stateFileName = ".comicviewer.json"
    private static let legacyFileName = ".landscape-chapters.json"

    init(reader: ReaderSession, offlineStore: OfflineComicStore? = nil, history: RemoteReadingHistory = .shared) {
        self.reader = reader
        self.archiveOpener = ArchiveOpener(reader: reader)
        self.remoteOpener = RemoteOpener(reader: reader, offlineStore: offlineStore ?? .shared, history: history)
    }

    // MARK: Opening

    /// `startIndex` opens directly at that page (used by the chapter grid), overriding resume.
    func open(urls: [URL], startIndex: Int? = nil) {
        cancel()

        let urls = urls.map(\.standardizedFileURL)
        guard let first = urls.first else { return }

        if urls.count == 1, LibraryModel.isWebComic(first) {
            remoteOpener.openWebComic(first, startIndex: startIndex)
            return
        }

        let generation = reader.prepareForOpen(
            name: first.lastPathComponent,
            remote: false
        )

        if urls.count == 1, ArchiveExtractor.isArchive(first) {
            guard reader.openGeneration == generation else { return }
            archiveOpener.open(first, startIndex: startIndex)
            return
        }

        Task { await ArchiveSessionManager.shared.setCurrent(nil) }

        localOpeningTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { () -> (pages: [URL], folder: URL?, initial: URL?, start: Int?) in
                if urls.count == 1, (try? first.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    let direct = FileScanner.scan(first)
                    return (direct.isEmpty ? FileScanner.scanRecursive(first) : direct, first, nil, startIndex)
                }
                let supported = urls.filter(SupportedTypes.isSupported)
                if supported.count == 1 {
                    let folder = supported[0].deletingLastPathComponent()
                    let direct = FileScanner.scan(folder)
                    return (direct.isEmpty ? FileScanner.scanRecursive(folder) : direct, folder, supported[0], nil)
                }
                return (FileScanner.sorted(supported), supported.first?.deletingLastPathComponent(), nil, 0)
            }
            let prepared = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
            guard let self, !Task.isCancelled, reader.openGeneration == generation else { return }
            guard !prepared.pages.isEmpty else { reader.finishOpening(); return }
            let key = (urls.count == 1 || prepared.initial != nil) ? prepared.folder.map { CentralStore.key(for: $0) } : nil
            let legacy = key == nil ? [] : prepared.folder.map {
                [$0.appendingPathComponent(Self.stateFileName), $0.appendingPathComponent(Self.legacyFileName)]
            } ?? []
            await reader.openPreparedComic(items: prepared.pages, folder: prepared.folder, comicKey: key,
                legacyStateURLs: legacy, initialImage: prepared.initial, start: prepared.start)
        }
    }

    /// Open a library remote issue, optionally at a specific page.
    func openRemote(_ comic: Comic, startIndex: Int? = nil) {
        localOpeningTask?.cancel(); localOpeningTask = nil
        archiveOpener.cancel()
        remoteOpener.openRemote(comic, startIndex: startIndex)
    }

    /// Cancel opener-owned work. Each specialized opener owns its own asynchronous work.
    func cancel() {
        localOpeningTask?.cancel(); localOpeningTask = nil
        archiveOpener.cancel()
        remoteOpener.cancel()
    }
}
