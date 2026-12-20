import Foundation
import CoreServices

/// Watches a directory (file-level) via FSEvents and calls `handler` on the main queue whenever
/// anything inside changes — so external edits to the collections folder are picked up live.
final class DirectoryWatcher {
    private let state: State
    var isWatching: Bool { state.isWatching }
    var isStarting: Bool { state.isStarting }

    init(path: String, createIfMissing: Bool = true, handler: @escaping () -> Void) {
        state = State(path: path, createIfMissing: createIfMissing, handler: handler)
    }
    func start() { state.start() }
    deinit { state.stop() }

    /// Stream creation can block in the filesystem (including OS access checks). Its entire
    /// lifecycle and callbacks share a utility queue; only the caller's handler runs on main.
    private final class State {
        let queue = DispatchQueue(label: "org.example.comicviewer.directory-watch", qos: .utility)
        let path: String
        let createIfMissing: Bool
        let handler: () -> Void
        private var stream: FSEventStreamRef?
        private let lock = NSLock()
        private var watching = false
        private var starting = false
        var isStarting: Bool { lock.lock(); defer { lock.unlock() }; return starting }
        var isWatching: Bool { lock.lock(); defer { lock.unlock() }; return watching }

        init(path: String, createIfMissing: Bool, handler: @escaping () -> Void) {
            self.path = path; self.createIfMissing = createIfMissing; self.handler = handler
        }
        func start() {
            lock.lock()
            guard !watching && !starting else { lock.unlock(); return }
            starting = true
            lock.unlock()
            queue.async { [self] in
                defer { lock.lock(); starting = false; lock.unlock() }
                guard stream == nil else { return }
                if createIfMissing { try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) }
                var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                                  retain: nil, release: nil, copyDescription: nil)
                let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
                    guard let info else { return }
                    let handler = Unmanaged<State>.fromOpaque(info).takeUnretainedValue().handler
                    DispatchQueue.main.async(execute: handler)
                }
                guard let created = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, [path] as CFArray,
                    FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
                    FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot)) else { return }
                FSEventStreamSetDispatchQueue(created, queue)
                if FSEventStreamStart(created) {
                    stream = created
                    lock.lock(); watching = true; lock.unlock()
                } else {
                    FSEventStreamInvalidate(created)
                    FSEventStreamRelease(created)
                }
            }
        }
        func stop() {
            queue.async { [self] in
                guard let stream else { return }
                FSEventStreamStop(stream)
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
                self.stream = nil
                lock.lock(); watching = false; lock.unlock()
            }
        }
    }
}

/// Coalesces changes across roots and cancels pending rescans when roots change.
@MainActor
final class LibraryRootMonitor {
    private var watchers: [DirectoryWatcher] = []
    private var pendingRescan: Task<Void, Never>?
    var active: Bool { watchers.allSatisfy { $0.isWatching || $0.isStarting } }

    func watch(_ folders: [URL], rescan: @escaping @MainActor () -> Void) {
        pendingRescan?.cancel()
        watchers = folders.map { folder in
            let watcher = DirectoryWatcher(path: folder.path, createIfMissing: false) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pendingRescan?.cancel()
                    self.pendingRescan = Task { [weak self] in
                        try? await Task.sleep(for: .seconds(2))
                        guard self != nil, !Task.isCancelled else { return }
                        rescan()
                    }
                }
            }
            watcher.start()
            return watcher
        }
    }
}
