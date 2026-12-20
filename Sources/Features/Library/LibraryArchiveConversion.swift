import Foundation
import Observation

/// Owns the single conversion worker, pending paths and settings progress.
@MainActor
@Observable
final class LibraryArchiveConversion {
    var didFinish: (() -> Void)?

    var autoConvertToZip = UserDefaults.standard.bool(forKey: "library.autoConvertToZip") {
        didSet {
            UserDefaults.standard.set(autoConvertToZip, forKey: "library.autoConvertToZip")
            if !autoConvertToZip {
                for item in normalizationQueue where item.automatic {
                    normalizationPaths.remove(item.url.standardizedFileURL.path)
                }
                normalizationQueue.removeAll { $0.automatic }
                UserDefaults.standard.removeObject(forKey: "library.autoZipPendingPaths")
            }
        }
    }

    private var normalizationQueue: [(url: URL, automatic: Bool)] = []
    private var normalizationWorkerRunning = false
    private var normalizationPaths = Set<String>()

    func normalizeNewArchives(_ found: [Comic]) {
        let archives = found.filter { $0.isArchive && $0.url.isFileURL }.map(\.url)
        let additions = AutoZipDiscovery.newArchives(archives, defaults: .standard)
        if autoConvertToZip {
            let pending = Set(UserDefaults.standard.stringArray(forKey: "library.autoZipPendingPaths") ?? [])
            let added = Set(additions.map { $0.standardizedFileURL.path })
            let requested = archives.filter { pending.contains($0.standardizedFileURL.path) || added.contains($0.standardizedFileURL.path) }
            UserDefaults.standard.set(requested.map { $0.standardizedFileURL.path }, forKey: "library.autoZipPendingPaths")
            enqueueNormalization(requested, automatic: true)
        }
    }

    private func enqueueNormalization(_ urls: [URL], automatic: Bool) {
        for url in urls where normalizationPaths.insert(url.standardizedFileURL.path).inserted {
            normalizationQueue.append((url, automatic))
        }
        guard !normalizationWorkerRunning, !normalizationQueue.isEmpty else { return }
        normalizationWorkerRunning = true
        normalizeProgress = (0, normalizationQueue.count, 0)
        Task {
            var done = 0, converted = 0
            while !normalizationQueue.isEmpty {
                let item = normalizationQueue.removeFirst()
                if !item.automatic || autoConvertToZip {
                    let changed = await Task.detached(priority: .utility) {
                        // Let newly copied files settle before inspecting or rewriting them.
                        if item.automatic {
                            var previous = ArchiveFingerprint(archive: item.url)
                            while true {
                                try? await Task.sleep(for: .seconds(2))
                                guard FileManager.default.fileExists(atPath: item.url.path) else { return false }
                                guard let current = ArchiveFingerprint(archive: item.url) else { return false }
                                if previous == current { break }
                                previous = current
                            }
                        }
                        let wasZip = ArchiveExtractor.list(item.url)?.type.caseInsensitiveCompare("zip") == .orderedSame
                        return ArchiveExtractor.normalizeToZip(item.url) && !wasZip
                    }.value
                    if changed { converted += 1 }
                }
                normalizationPaths.remove(item.url.standardizedFileURL.path)
                if item.automatic {
                    let remaining = (UserDefaults.standard.stringArray(forKey: "library.autoZipPendingPaths") ?? [])
                        .filter { $0 != item.url.standardizedFileURL.path }
                    UserDefaults.standard.set(remaining, forKey: "library.autoZipPendingPaths")
                }
                done += 1
                normalizeProgress = (done, done + normalizationQueue.count, converted)
            }
            normalizationWorkerRunning = false
            normalizeProgress = nil
            didFinish?()
        }
    }

    /// Progress of manual and automatic conversion: archives checked / total, plus how many were
    /// actually converted. `nil` when idle. Drives the Settings → Library progress UI.
    private(set) var normalizeProgress: (done: Int, total: Int, converted: Int)?

    /// Rewrite every RAR-backed comic in the library as a stored ZIP so it streams page-by-page.
    /// Lossless and in place (see `ArchiveExtractor.normalizeToZip`); already-ZIP comics are skipped
    /// cheaply. Runs sequentially off-main to avoid hammering the disk with parallel extractions.
    func normalizeLibraryToZip(_ comics: [Comic]) {
        enqueueNormalization(comics.filter(\.isArchive).map(\.url), automatic: false)
    }
}

/// Remember discoveries even while disabled, so enabling never rewrites an existing library.
/// The first scan establishes a baseline; subsequent launches still detect newly added files.
enum AutoZipDiscovery {
    static func newArchives(_ urls: [URL], defaults: UserDefaults) -> [URL] {
        let key = "library.autoZipKnownPaths"
        let previous = defaults.stringArray(forKey: key).map(Set.init)
        let paths = Set(urls.map { $0.standardizedFileURL.path })
        defaults.set(Array(paths).sorted(), forKey: key)
        guard let previous else { return [] }
        return urls.filter { !previous.contains($0.standardizedFileURL.path) }
    }
}
