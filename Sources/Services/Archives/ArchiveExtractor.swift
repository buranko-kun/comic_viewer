import Foundation
import Darwin

/// Extracts a comic archive (.cbz/.cbr/.zip/.rar/.7z) into a temporary directory so the
/// rest of the app can treat it like a normal folder. Uses `unar` (primary; handles the
/// RAR methods 7-Zip can't) with a `7zz` fallback — the same tools the automation uses.
enum ArchiveExtractor {
    static let extensions: Set<String> = ["cbz", "cbr", "zip", "rar", "7z"]

    static func isArchive(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }

    /// Archive members must be relative paths and must never traverse filesystem links.
    static func safeEntry(_ entry: String) -> Bool {
        guard !entry.isEmpty, !entry.hasPrefix("/"), !entry.contains("\\"),
              !entry.contains(":"), !entry.contains("\0") else { return false }
        return !entry.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    }

    static func containedURL(_ entry: String, under root: URL, requireFile: Bool = false) -> URL? {
        guard safeEntry(entry) else { return nil }
        let root = root.standardizedFileURL.resolvingSymlinksInPath()
        let url = root.appendingPathComponent(entry).standardizedFileURL
        guard url.path.hasPrefix(root.path + "/") else { return nil }
        var current = root
        for component in entry.split(separator: "/") {
            current.appendPathComponent(String(component))
            if (try? current.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { return nil }
        }
        guard url.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else { return nil }
        if requireFile {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  (attributes[.referenceCount] as? NSNumber)?.intValue == 1 else { return nil }
        }
        return url
    }

    /// Extract synchronously (call off the main thread). Returns the temp dir, or nil.
    static func extract(_ archive: URL) -> URL? {
        guard list(archive) != nil else { return nil }
        guard let dest = try? TemporaryWorkStore.shared.makeURL(directory: true) else { return nil }

        let unar = firstExecutable(["/opt/homebrew/bin/unar", "/usr/local/bin/unar"])
        let sevenz = firstExecutable(["/opt/homebrew/bin/7zz", "/opt/homebrew/bin/7z",
                                      "/usr/local/bin/7zz"])
        let ok =
            (unar.map { run($0, ["-q", "-f", "-D", "-o", dest.path, archive.path]) } ?? false)
            || (sevenz.map { run($0, ["x", "-y", "-o" + dest.path, archive.path]) } ?? false)

        if ok, containsImage(dest) { return dest }
        try? FileManager.default.removeItem(at: dest)
        return nil
    }

    /// True if the archive holds page images at any level (so the reader can open it directly).
    /// False for a bundle of nested archives (e.g. a .zip of .cbz files) — those need extracting.
    /// If no inspector tool is available, assumes true (don't touch the file).
    static func hasImageEntries(_ archive: URL) -> Bool {
        guard let z = firstExecutable(["/opt/homebrew/bin/7zz", "/opt/homebrew/bin/7z",
                                       "/usr/local/bin/7zz"]) else { return true }
        let out = runCapture(z, ["l", "-slt", "-ba", archive.path])
        for line in (out ?? "").split(separator: "\n") {
            let l = line.trimmingCharacters(in: .whitespaces)
            guard l.lowercased().hasPrefix("path = ") else { continue }
            let ext = (String(l.dropFirst(7)) as NSString).pathExtension.lowercased()
            if SupportedTypes.extensions.contains(ext) { return true }
        }
        return false
    }

    /// Validate the complete container before a downloaded archive is published. A successful
    /// listing alone is insufficient: truncated members and bad CRCs can still list normally.
    static func isReadableComicArchive(_ archive: URL) -> Bool {
        guard let tool = sevenz,
              run(tool, ["t", "-y", "--", archive.path]),
              let listing = list(archive), !listing.entries.isEmpty else { return false }
        return listing.entries.contains { path in
            let ext = (path as NSString).pathExtension.lowercased()
            return SupportedTypes.extensions.contains(ext) || extensions.contains(ext) || ext == "pdf"
        }
    }

    /// Extract `archive` into a folder named after it (beside the archive), so its contents —
    /// nested comics or loose images — become part of the library. Returns the folder, or nil.
    static func extractInto(_ archive: URL, preferred folder: URL) -> URL? {
        guard list(archive) != nil else { return nil }
        let fm = FileManager.default
        var dest = folder
        var n = 2
        while fm.fileExists(atPath: dest.path) {
            dest = folder.deletingLastPathComponent()
                .appendingPathComponent(folder.lastPathComponent + " (\(n))", isDirectory: true)
            n += 1
        }
        guard let staging = try? TemporaryWorkStore.shared.makeURL(beside: folder.deletingLastPathComponent(), directory: true) else { return nil }
        defer {
            try? fm.removeItem(at: staging)
            TemporaryWorkStore.shared.release(staging)
        }

        let unar = firstExecutable(["/opt/homebrew/bin/unar", "/usr/local/bin/unar"])
        let sevenz = firstExecutable(["/opt/homebrew/bin/7zz", "/opt/homebrew/bin/7z", "/usr/local/bin/7zz"])
        let ok =
            (unar.map { run($0, ["-q", "-f", "-D", "-o", staging.path, archive.path]) } ?? false)
            || (sevenz.map { run($0, ["x", "-y", "-o" + staging.path, archive.path]) } ?? false)

        if ok, let items = try? fm.contentsOfDirectory(atPath: staging.path), !items.isEmpty {
            do { try fm.moveItem(at: staging, to: dest); return dest } catch { return nil }
        }
        return nil
    }

    // MARK: - On-demand streaming (extract specific entries instead of the whole archive)

    static var sevenz: String? {
        firstExecutable(["/opt/homebrew/bin/7zz", "/opt/homebrew/bin/7z", "/usr/local/bin/7zz"])
    }
    static var unar: String? {
        firstExecutable(["/opt/homebrew/bin/unar", "/usr/local/bin/unar"])
    }

    /// Archive `type` (e.g. "zip", "Rar", "7z") plus its non-directory entry paths in stored
    /// order, via `7zz l -slt`. Returns nil when no `7zz` is available. The type lets the caller
    /// stream only formats with cheap, reliable random access (ZIP) and full-extract the rest —
    /// per-entry `7zz` extraction of RAR/solid archives is slow or unsupported.
    static func list(_ archive: URL) -> (type: String, entries: [String])? {
        guard let z = sevenz else { return nil }
        // No `-ba`: keep the header block so we can read its `Type =`.
        guard let out = runCapture(z, ["l", "-slt", "--", archive.path]) else { return nil }
        var type = ""
        var entries: [String] = []
        for block in out.components(separatedBy: "\n\n") {
            var path: String?
            var isDir = false
            var blockType: String?
            var link = false
            for line in block.split(separator: "\n") {
                if line.hasPrefix("Symbolic Link = ") || line.hasPrefix("Hard Link = ")
                    || (line.hasPrefix("Attributes = ") && line.split(separator: " ").contains(where: { $0.hasPrefix("l") })) {
                    link = true
                }
                if line.hasPrefix("Type = ") { blockType = String(line.dropFirst(7)) }
                else if line.hasPrefix("Path = ") { path = String(line.dropFirst(7)) }
                else if line.hasPrefix("Folder = ") && line.hasSuffix("+") { isDir = true }
                else if line.hasPrefix("Attributes = ") && line.contains("D") { isDir = true }
            }
            if let t = blockType {           // the archive-info header block, not an entry
                if type.isEmpty { type = t }
                continue
            }
            if let p = path {
                guard safeEntry(p) else { return nil }
                guard !link else { return nil }
                if !isDir { entries.append(p) }
            }
        }
        return type.isEmpty ? nil : (type, entries)
    }

    /// One checked directory per streamed open. Refuse reuse if the file changes.
    struct CheckedListing: Sendable {
        let archive: URL
        let type: String
        let entries: [String]
        private let fingerprint: ArchiveFingerprint

        init?(_ archive: URL) {
            guard let before = ArchiveFingerprint(archive: archive),
                  let listing = ArchiveExtractor.list(archive),
                  before == ArchiveFingerprint(archive: archive) else { return nil }
            self.archive = archive
            fingerprint = before
            type = listing.type
            entries = listing.entries
        }

        func matches(_ url: URL) -> Bool {
            archive == url && fingerprint == ArchiveFingerprint(archive: url)
        }
    }

    /// Extract just `entries` (archive-internal paths, tree preserved) into `dir`, skipping any
    /// already present. Returns false if `7zz` is missing or the command fails — the caller then
    /// decides whether every needed file actually landed. RAR3/solid archives may report success
    /// yet produce nothing, so callers must verify the files they need exist.
    @discardableResult
    static func extractEntries(_ archive: URL, _ entries: [String], into dir: URL,
                               checked: CheckedListing? = nil) -> Bool {
        guard !entries.isEmpty else { return true }
        guard let listing = checked ?? CheckedListing(archive), listing.matches(archive),
              entries.allSatisfy({ listing.entries.contains($0) && containedURL($0, under: dir) != nil }) else { return false }
        guard let z = sevenz else { return false }
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let ok = run(z, ["x", "-y", "-aos", "-o" + dir.path, "--", archive.path] + entries)
        // A RAR using a method `7zz` can't decompress *lists* fine but extracts a 0-byte stub and
        // errors out. Delete those stubs so `-aos` won't later skip them and the caller sees the
        // page as missing (→ falls back to a full `unar` extract that can read it).
        for entry in entries {
            guard let u = containedURL(entry, under: dir, requireFile: true) else { continue }
            if fm.fileExists(atPath: u.path), fileSize(u) == 0 { try? fm.removeItem(at: u) }
        }
        return ok
    }

    /// Size in bytes of a file, or 0 if it's missing/empty/unreadable.
    static func fileSize(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
    }

    /// Repackage a non-ZIP comic (e.g. a RAR-backed `.cbr`/`.cbz`) into a ZIP **in place** so it
    /// streams page-by-page. Lossless — the page images are copied verbatim (stored, not
    /// recompressed); only the container format changes. The original filename is kept (streaming
    /// keys off the real archive type, not the extension), so the library path and its saved
    /// chapters/resume stay valid. Returns true when the file is (now) a streamable ZIP, false on
    /// failure — in which case the original is left untouched. Runs synchronously; call off-main.
    @discardableResult
    static func normalizeToZip(_ archive: URL) -> Bool {
        guard let original = ArchiveFingerprint(archive: archive),
              let z = sevenz, let listing = list(archive) else { return false }
        if listing.type.caseInsensitiveCompare("zip") == .orderedSame { return true }
        let isImage: (String) -> Bool = {
            SupportedTypes.extensions.contains(($0 as NSString).pathExtension.lowercased())
        }
        let srcImages = listing.entries.filter(isImage).count
        guard srcImages > 0 else { return false }

        let fm = FileManager.default
        guard let extracted = extract(archive) else { return false }
        defer { try? fm.removeItem(at: extracted) }

        // Build the ZIP beside the original (same volume → atomic rename later). `-mx=0` stores
        // the already-compressed images; running in `extracted` keeps entry paths relative.
        guard let zipTmp = try? TemporaryWorkStore.shared.makeURL(beside: archive.deletingLastPathComponent(), extension: "zip") else { return false }
        defer {
            try? fm.removeItem(at: zipTmp)
            TemporaryWorkStore.shared.release(zipTmp)
        }
        guard run(z, ["a", "-tzip", "-mx=0", "--", zipTmp.path, "."], inDir: extracted),
              let newListing = list(zipTmp),
              newListing.type.caseInsensitiveCompare("zip") == .orderedSame,
              newListing.entries.filter(isImage).count == srcImages   // no pages dropped
        else { try? fm.removeItem(at: zipTmp); return false }

        // A download/copy may still be writing this file. Never replace a source that changed
        // while it was being inspected or extracted; a later conversion can retry safely.
        guard ArchiveFingerprint(archive: archive) == original else {
            try? fm.removeItem(at: zipTmp)
            return false
        }

        // Same-volume atomic replacement keeps the original intact until the new ZIP is ready.
        // There is no intermediate backup-only state to recover after a crash.
        return zipTmp.path.withCString { source in
            archive.path.withCString { target in Darwin.rename(source, target) == 0 }
        }
    }

    /// Fill `dir` with the archive's full contents (skipping files already extracted on-demand),
    /// so pages the reader hasn't jumped to yet are ready. Best-effort: `7zz` first, `unar` fallback.
    @discardableResult
    static func extractAllInto(_ archive: URL, dir: URL) -> Bool {
        guard let listing = list(archive), listing.entries.allSatisfy({ containedURL($0, under: dir) != nil }) else { return false }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let z = sevenz, run(z, ["x", "-y", "-aos", "-o" + dir.path, "--", archive.path]) { return true }
        if let u = unar { return run(u, ["-q", "-f", "-D", "-o", dir.path, archive.path]) }
        return false
    }

    // MARK: - helpers

    private static func firstExecutable(_ paths: [String]) -> String? {
        paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    // Wait for the process exit notification without spinning the calling thread's
    // run loop. Capture callers must drain stdout before waiting for termination.
    private static func launch(_ process: Process) -> DispatchSemaphore? {
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { return nil }
        return exited
    }

    private static func runCapture(_ tool: String, _ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard let exited = launch(p) else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        exited.wait()
        guard p.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func run(_ tool: String, _ args: [String], inDir: URL? = nil) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.currentDirectoryURL = inDir
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard let exited = launch(p) else { return false }
        exited.wait()
        return p.terminationStatus == 0
    }

    private static func containsImage(_ dir: URL) -> Bool {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else {
            return false
        }
        for case let u as URL in e where SupportedTypes.isSupported(u) { return true }
        return false
    }
}
