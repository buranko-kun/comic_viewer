import Foundation
import Swifter

/// An OPDS 1.2 catalog over the same LAN server, so any OPDS reader (KOReader, Panels, Chunky, …)
/// can browse and download the library — no custom client needed. It mirrors the folder tree as
/// navigation feeds and comics as acquisition entries whose download link is a **CBZ**:
///   • an existing `.cbz`/`.zip` is streamed **raw** (chunked — safe even for multi-GB omnibuses),
///   • a folder-of-images or other archive (`.cbr`/`.rar`/`.7z`) is packed into a CBZ on demand
///     (cached), so readers always get a format they open cleanly.
/// Every generated href carries `?code=` so the whole catalog is self-authenticating; the auth
/// middleware also accepts HTTP Basic (password = code) for readers that prompt for credentials.
enum OPDSServer {
    private static let navType = "application/atom+xml;profile=opds-catalog;kind=navigation"
    private static let acqType = "application/atom+xml;profile=opds-catalog;kind=acquisition"
    private static let cbzType = "application/vnd.comicbook+zip"

    static func register(on s: HttpServer, code: String, sharing: SharingLibrary) {
        func q(_ path: String) -> String { path.contains("?") ? "\(path)&code=\(code)" : "\(path)?code=\(code)" }

        // Root: the library's top level.
        let root: (HttpRequest) -> HttpResponse = { _ in
            guard let level = onMainSync({ opdsLevel(sharing: sharing, dirToken: nil) }) else { return .raw(404, "Not Found", ["Content-Length": "0"], nil) }
            return xml(feed(level, selfHref: q("/opds"), code: code))
        }
        s["/opds"] = root
        s["/opds/"] = root

        // A drilled-in folder level.
        s["/opds/library"] = { req in
            let dir = req.queryParams.first { $0.0 == "dir" }?.1
            guard let dir, let level = onMainSync({ opdsLevel(sharing: sharing, dirToken: dir) }) else { return .raw(404, "Not Found", ["Content-Length": "0"], nil) }
            return xml(feed(level, selfHref: q("/opds/library?dir=\(dir)"), code: code))
        }

        // Download a comic as CBZ.
        s["/opds/comic/:id/file.cbz"] = { req in
            guard let id = req.params[":id"], let rc = resolveComic(id, sharing: sharing) else { return .raw(404, "Not Found", ["Content-Length": "0"], nil) }
            guard let file = CBZBuilder.shared.cbz(forComicPath: rc.path, isArchive: rc.isArchive) else {
                return .raw(404, "Not Found", ["Content-Length": "0"], nil)
            }
            return streamFile(file.url, downloadName: file.name)
        }

        // Cover thumbnail.
        s["/opds/comic/:id/cover"] = { req in
            guard let id = req.params[":id"], let rc = resolveComic(id, sharing: sharing) else { return .raw(404, "Not Found", ["Content-Length": "0"], nil) }
            guard let data = PageIndex.shared.withPageFile(forComicPath: rc.path, isArchive: rc.isArchive, index: 0, {
                ServerImage.jpegData(from: $0, maxPixel: 500)
            }) else {
                return .raw(404, "Not Found", ["Content-Length": "0"], nil)
            }
            return .ok(.data(data, contentType: "image/jpeg"))
        }
    }

    // MARK: - Feed XML

    private struct Level { let title: String; let groups: [(token: String, name: String)]; let comics: [(token: String, title: String)] }

    private static func feed(_ level: Level, selfHref: String, code: String) -> String {
        func q(_ path: String) -> String { path.contains("?") ? "\(path)&code=\(code)" : "\(path)?code=\(code)" }
        let updated = iso8601(Date())
        var body = ""
        // Navigation entries (sub-folders).
        for g in level.groups {
            body += """
            <entry>
              <title>\(esc(g.name))</title>
              <id>urn:folder:\(g.token)</id>
              <updated>\(updated)</updated>
              <link rel="subsection" href="\(attr(q("/opds/library?dir=\(g.token)")))" type="\(acqType)"/>
            </entry>

            """
        }
        // Acquisition entries (comics).
        for c in level.comics {
            body += """
            <entry>
              <title>\(esc(c.title))</title>
              <id>urn:comic:\(c.token)</id>
              <updated>\(updated)</updated>
              <link rel="http://opds-spec.org/image/thumbnail" href="\(attr(q("/opds/comic/\(c.token)/cover")))" type="image/jpeg"/>
              <link rel="http://opds-spec.org/acquisition" href="\(attr(q("/opds/comic/\(c.token)/file.cbz")))" type="\(cbzType)"/>
            </entry>

            """
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom" xmlns:opds="http://opds-spec.org/2010/catalog">
          <id>urn:comicviewer:opds\(selfHref)</id>
          <title>\(esc(level.title))</title>
          <updated>\(updated)</updated>
          <link rel="self" href="\(attr(selfHref))" type="\(navType)"/>
          <link rel="start" href="\(attr(q("/opds")))" type="\(navType)"/>
        \(body)</feed>
        """
    }

    // MARK: - Main-actor snapshot

    @MainActor private static func opdsLevel(sharing: SharingLibrary, dirToken: String?) -> Level? {
        let library = sharing.library()
        var dir: URL?
        var title = "Library"
        if let token = dirToken, let path = decodePath(token) {
            let u = URL(fileURLWithPath: path).standardizedFileURL
            guard library.folders.contains(where: { u.path.hasPrefix($0.standardizedFileURL.path) }) else { return nil }
            dir = u
            title = u.lastPathComponent
        }
        let entries = library.entries(at: dir)
        let groups = entries.groups.map { (token: encodePath($0.url.path), name: $0.name) }
        let comics = entries.comics.map { (token: encodePath($0.url.path), title: $0.title) }
        return Level(title: title, groups: groups, comics: comics)
    }

    private static func resolveComic(_ id: String, sharing: SharingLibrary) -> (path: String, isArchive: Bool)? {
        guard let path = decodePath(id) else { return nil }
        return onMainSync {
            guard let c = sharing.comic(at: path) else { return nil }
            return (c.url.path, c.isArchive)
        }
    }

    // MARK: - Responses

    private static func xml(_ s: String) -> HttpResponse {
        .raw(200, "OK", ["Content-Type": "application/atom+xml;charset=utf-8", "Content-Length": String(Data(s.utf8).count)]) { writer in
            try writer.write(Data(s.utf8))
        }
    }

    /// Stream a file to the client in chunks, so a multi-GB CBZ never loads fully into memory.
    private static func streamFile(_ url: URL, downloadName: String) -> HttpResponse {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .raw(404, "Not Found", ["Content-Length": "0"], nil) }
        let size: UInt64
        do { size = try handle.seekToEnd(); try handle.seek(toOffset: 0) }
        catch { try? handle.close(); return .raw(404, "Not Found", ["Content-Length": "0"], nil) }
        let headers = [
            "Content-Type": cbzType,
            "Content-Length": String(size),
            "Content-Disposition": "attachment; filename=\"\(downloadName)\""
        ]
        return .raw(200, "OK", headers) { writer in
            defer { try? handle.close() }
            while true {
                let chunk = try handle.read(upToCount: 256 * 1024) ?? Data()
                if chunk.isEmpty { break }
                try writer.write(chunk)
            }
        }
    }

    // MARK: - XML escaping / dates

    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
    private static func attr(_ s: String) -> String {
        esc(s).replacingOccurrences(of: "\"", with: "&quot;")
    }
    private static func iso8601(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        return f.string(from: d)
    }
}

/// Builds and caches a CBZ for a comic so OPDS readers always get a clean zip. Existing `.cbz`/`.zip`
/// files are returned as-is (streamed raw by the caller). Folders and other archives are packed once
/// into managed, generation-specific temporary directories. A bounded cache retains completed
/// packages; active callers keep their package alive across cache invalidation.
final class CBZBuilder {
    static let shared = CBZBuilder()
    private let lock = NSLock()
    final class Package {
        let url: URL
        let name: String
        private let directory: URL?
        init(url: URL, name: String, directory: URL? = nil) {
            self.url = url; self.name = name; self.directory = directory
        }
        deinit { if let directory { try? FileManager.default.removeItem(at: directory) } }
    }
    private struct Snapshot: Equatable {
        let source: ArchiveFingerprint?
        let pages: [ArchiveFingerprint?]
        let paths: [String]
    }
    private var built: [String: (Snapshot, Package)] = [:]
    private var order: [String] = []

    func cbz(forComicPath path: String, isArchive: Bool) -> Package? {
        let comicURL = URL(fileURLWithPath: path)
        let name = comicURL.deletingPathExtension().lastPathComponent + ".cbz"
        let ext = comicURL.pathExtension.lowercased()
        if isArchive, ext == "cbz" || ext == "zip" {
            return Package(url: comicURL, name: name)
        }
        lock.lock(); defer { lock.unlock() }
        let original = ArchiveFingerprint(archive: comicURL)
        guard original != nil else { return nil }
        return PageIndex.shared.withAllPageFiles(forComicPath: path, isArchive: isArchive) { pages in
            guard !pages.isEmpty else { return nil }
            func snapshot() -> Snapshot {
                Snapshot(source: ArchiveFingerprint(archive: comicURL),
                         pages: pages.map { ArchiveFingerprint(archive: $0) }, paths: pages.map(\.path))
            }
            let before = snapshot()
            guard before.source == original, before.pages.allSatisfy({ $0 != nil }) else { return nil }
            if let (saved, package) = built[path], saved == before,
               FileManager.default.fileExists(atPath: package.url.path) {
                order.removeAll { $0 == path }; order.append(path)
                return package
            }
            guard let directory = try? TemporaryWorkStore.shared.makeURL(directory: true) else { return nil }
            let output = directory.appendingPathComponent("book.cbz")
            let package = Package(url: output, name: name, directory: directory)
            guard Self.build(pages: pages, to: output), snapshot() == before else { return nil }
            built[path] = (before, package)
            order.removeAll { $0 == path }; order.append(path)
            while order.count > 8 { built[order.removeFirst()] = nil }
            return package
        }
    }

    /// Pack `pages` (in order) into a stored (uncompressed — images already are) CBZ. Numbered
    /// symlinks give clean, collision-free, correctly-ordered entry names; `zip` follows the links
    /// and stores each page's content.
    private static func build(pages: [URL], to out: URL) -> Bool {
        guard let zip = firstExecutable(["/usr/bin/zip"]) else { return false }
        guard let stage = try? TemporaryWorkStore.shared.makeURL(directory: true) else { return false }
        defer { try? FileManager.default.removeItem(at: stage) }

        var names: [String] = []
        for (i, p) in pages.enumerated() {
            let e = p.pathExtension.isEmpty ? "jpg" : p.pathExtension
            let name = String(format: "%05d.%@", i + 1, e)
            let link = stage.appendingPathComponent(name)
            do { try FileManager.default.createSymbolicLink(at: link, withDestinationURL: p) }
            catch { return false }
            names.append(name)
        }
        guard !names.isEmpty else { return false }
        try? FileManager.default.removeItem(at: out)   // rebuild fresh

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: zip)
        proc.currentDirectoryURL = stage
        proc.arguments = ["-0", "-q", "-X", out.path] + names   // follows symlinks → stores content
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do { try proc.run(); proc.waitUntilExit() } catch { return false }
        return proc.terminationStatus == 0 && FileManager.default.fileExists(atPath: out.path)
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        built.removeAll(); order.removeAll()
    }

    private static func firstExecutable(_ paths: [String]) -> String? {
        paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
