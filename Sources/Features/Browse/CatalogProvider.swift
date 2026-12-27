import Foundation

/// Fetches a source URL and normalizes whatever it serves into a `RemoteCatalog`. JSON (the
/// app schema) is the primary format; anything else is tried as OPDS via the existing
/// `OPDSClient`, so both work with zero UI changes. New formats plug in here without touching
/// the Online UI or the downloader.
enum CatalogClient {
    enum CatalogError: LocalizedError {
        case badResponse(Int)
        case unrecognized
        var errorDescription: String? {
            switch self {
            case .badResponse(let c): return "Server returned HTTP \(c)."
            case .unrecognized:       return "That URL didn't return a JSON catalog or OPDS feed."
            }
        }
    }

    static func catalog(at url: URL, onPreview: (@MainActor (RemoteCatalog) -> Void)? = nil,
                        onNextStartupShelf: (@MainActor ([RemoteComic]) -> Void)? = nil) async throws -> RemoteCatalog {
        let data: Data
        let fingerprint = url.isFileURL ? try? LocalCatalogLoader.Fingerprint(url: url) : nil
        if url.isFileURL {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } else {
            let (downloaded, response) = try await URLSession.shared.data(from: url)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw CatalogError.badResponse(http.statusCode)
            }
            data = downloaded
        }
        if looksLikeJSON(data) {
            if url.isFileURL, data.count >= 1_000_000, let onPreview {
                return try await LocalCatalogLoader.load(data, sourceURL: url, expectedFingerprint: fingerprint,
                    onNextStartupShelf: onNextStartupShelf, onPreview: onPreview)
            }
            return try JSONCatalogProvider.parse(data, sourceURL: url)
        }
        // Fallback: OPDS (Atom XML). Reuses the tested OPDS parser.
        let feed = OPDSClient.parse(data, feedURL: url)
        guard !feed.entries.isEmpty || feed.title != nil else { throw CatalogError.unrecognized }
        return adapt(feed)
    }

    /// True when the payload is a JSON object/array (first non-whitespace byte is `{` or `[`).
    private static func looksLikeJSON(_ data: Data) -> Bool {
        let ws: Set<UInt8> = [0x20, 0x09, 0x0A, 0x0D]     // space, tab, LF, CR
        guard let first = data.first(where: { !ws.contains($0) }) else { return false }
        return first == UInt8(ascii: "{") || first == UInt8(ascii: "[")
    }

    /// Adapt an OPDS feed into the normalized catalog model.
    private static func adapt(_ feed: OPDSFeed) -> RemoteCatalog {
        let name = feed.title ?? feed.feedURL.host ?? "Catalog"
        let comics: [RemoteComic] = feed.entries.filter { !$0.isNavigation }.map { e in
            // All acquisition links are mirrors, supported formats first.
            let acqs = e.links.filter(\.isAcquisition)
                .sorted { (ArchiveExtractor.extensions.contains($0.fileExtension ?? "") ? 0 : 1)
                          < (ArchiveExtractor.extensions.contains($1.fileExtension ?? "") ? 0 : 1) }
            return RemoteComic(
                id: feed.feedURL.absoluteString + "#" + e.id,
                title: e.title, description: e.summary, coverString: e.image?.href.absoluteString, series: nil,
                mirrors: acqs.map(\.href), hasMirrors: !acqs.isEmpty, format: e.acquisition?.fileExtension,
                metadata: [:], sourceName: name)
        }
        let children: [RemoteCatalog.ChildCatalog] = feed.entries.filter(\.isNavigation).map {
            .init(name: $0.title, url: $0.navigation!.href)
        }
        return RemoteCatalog(name: name, sourceURL: feed.feedURL, comics: comics, childCatalogs: children)
    }
}

/// A small shelf can be decoded independently of the full local manifest. It is never treated as
/// a complete catalog or used after the source file changes. All parsing runs off the main actor.
enum LocalCatalogLoader {
    struct Fingerprint: Codable, Equatable {
        let size: UInt64
        let modified: Date
        let fileNumber: UInt64
        init(url: URL) throws {
            let a = try FileManager.default.attributesOfItem(atPath: url.path)
            size = (a[.size] as? NSNumber)?.uint64Value ?? 0
            modified = a[.modificationDate] as? Date ?? .distantPast
            fileNumber = (a[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        }
    }
    private struct Bootstrap: Codable {
        let version: Int
        let fingerprint: Fingerprint
        let catalog: RemoteCatalog
    }

    static func load(_ data: Data, sourceURL: URL,
                     directory: URL = CentralStore.baseDir.appendingPathComponent("catalog-startup"),
                     expectedFingerprint: Fingerprint? = nil,
                     onNextStartupShelf: (@MainActor ([RemoteComic]) -> Void)? = nil,
                     onPreview: @MainActor (RemoteCatalog) -> Void) async throws -> RemoteCatalog {
        let fingerprint = try Fingerprint(url: sourceURL)
        if let expectedFingerprint, expectedFingerprint != fingerprint {
            return try JSONCatalogProvider.parse(data, sourceURL: sourceURL)
        }
        let file = directory.appendingPathComponent(CentralStore.sha256(sourceURL.absoluteString) + ".json")
        if let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
           let size = attributes[.size] as? NSNumber, size.intValue <= 2_000_000,
           let bytes = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode(Bootstrap.self, from: bytes),
           saved.version == 1, saved.fingerprint == fingerprint,
           saved.catalog.sourceURL == sourceURL, saved.catalog.comics.count <= 200 {
            try Task.checkCancellation()
            await onPreview(shelf(saved.catalog, comics: Array(saved.catalog.comics.prefix(18))))
            try await Task.sleep(for: .milliseconds(32))
            try Task.checkCancellation()
            await onPreview(saved.catalog)
        } else if let framing = try? CatalogJSONFraming(data: data) {
            // On a genuinely cold load, choose from entries decoded so far. Both prefix parses
            // include every earlier entry, preserving duplicate-title IDs exactly as full parsing.
            try Task.checkCancellation()
            let first = try JSONCatalogProvider.parse(framing.prefix(256, from: data), sourceURL: sourceURL)
            let visible = Array(first.comics.shuffled().prefix(18))
            await onPreview(shelf(first, comics: visible))
            await Task.yield()
            try Task.checkCancellation()
            let more = try JSONCatalogProvider.parse(framing.prefix(4096, from: data), sourceURL: sourceURL)
            let pinned = Set(visible.map(\.id))
            let remainder = more.comics.filter { !pinned.contains($0.id) }.shuffled().prefix(max(0, 200 - visible.count))
            let expanded = shelf(more, comics: visible + remainder)
            await onPreview(expanded)
        }
        try Task.checkCancellation()
        let catalog = try JSONCatalogProvider.parse(data, sourceURL: sourceURL)
        try Task.checkCancellation()
        // Next launch starts with a fresh random shelf drawn from the entire catalog.
        // Reuse the complete parser's normalized IDs and download links verbatim.
        if (try? Fingerprint(url: sourceURL)) == fingerprint {
            var indices = Set<Int>()
            var random: [RemoteComic] = []
            while random.count < min(200, catalog.comics.count) {
                let index = Int.random(in: catalog.comics.indices)
                if indices.insert(index).inserted { random.append(catalog.comics[index]) }
            }
            let next = shelf(catalog, comics: random)
            let saved = Bootstrap(version: 1, fingerprint: fingerprint, catalog: next)
            if let bytes = try? JSONEncoder().encode(saved), bytes.count <= 2_000_000 {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                if (try? bytes.write(to: file, options: .atomic)) != nil {
                    await onNextStartupShelf?(next.comics)
                }
            }
        }
        return catalog
    }

    private static func shelf(_ catalog: RemoteCatalog, comics: [RemoteComic]) -> RemoteCatalog {
        RemoteCatalog(name: catalog.name, sourceURL: catalog.sourceURL, comics: comics, childCatalogs: [])
    }
}

/// Frames JSON values without decoding the thousands of mirror URLs in each entry. Strings are
/// skipped with memchr, honoring escaped quotes; braces inside strings never affect nesting.
/// The standard decoder still validates every emitted prefix and the eventual full document.
struct CatalogJSONFraming {
    private let bodyStart: Int
    private let arrayEnd: Int
    private let entryEnds: [Int]

    init(data: Data) throws {
        let result: (Int, Int, [Int]) = try data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var i = 0
            func whitespace() { while i < bytes.count && [UInt8(32), 9, 10, 13].contains(bytes[i]) { i += 1 } }
            func invalid() -> NSError { NSError(domain: "CatalogJSONFraming", code: 1) }
            func string() throws {
                guard i < bytes.count, bytes[i] == 34 else { throw invalid() }
                i += 1
                while i < bytes.count {
                    guard let match = memchr(bytes.baseAddress! + i, 34, bytes.count - i) else { throw invalid() }
                    let end = bytes.baseAddress!.distance(to: match.assumingMemoryBound(to: UInt8.self))
                    var previous = end - 1
                    while previous >= 0 && bytes[previous] == 92 { previous -= 1 }
                    i = end + 1
                    if (end - 1 - previous).isMultiple(of: 2) { return }
                }
                throw invalid()
            }
            func value() throws {
                guard i < bytes.count else { throw invalid() }
                if bytes[i] == 34 { try string(); return }
                if bytes[i] == 123 || bytes[i] == 91 {
                    var stack: [UInt8] = [bytes[i] == 123 ? 125 : 93]
                    i += 1
                    while i < bytes.count {
                        switch bytes[i] {
                        case 34: try string()
                        case 123, 91:
                            guard stack.count < 128 else { throw invalid() }
                            stack.append(bytes[i] == 123 ? 125 : 93); i += 1
                        case 125, 93:
                            guard stack.popLast() == bytes[i] else { throw invalid() }
                            i += 1
                            if stack.isEmpty { return }
                        default: i += 1
                        }
                    }
                    throw invalid()
                }
                let start = i
                while i < bytes.count && ![UInt8(44), 93, 125, 32, 9, 10, 13].contains(bytes[i]) { i += 1 }
                guard i > start else { throw invalid() }
            }
            whitespace()
            guard i < bytes.count, bytes[i] == 123 else { throw invalid() }
            i += 1
            var framed: (Int, Int, [Int])?
            while true {
                whitespace()
                guard i < bytes.count else { throw invalid() }
                if bytes[i] == 125 { i += 1; break }
                let keyStart = i
                try string()
                let key = try JSONDecoder().decode(String.self, from: data.subdata(in: keyStart..<i))
                whitespace()
                guard i < bytes.count, bytes[i] == 58 else { throw invalid() }
                i += 1; whitespace()
                if key == "comics" {
                    guard framed == nil, i < bytes.count, bytes[i] == 91 else { throw invalid() }
                    i += 1
                    let start = i
                    var ends: [Int] = []
                    var entries = 0
                    whitespace()
                    while i < bytes.count && bytes[i] != 93 {
                        if entries.isMultiple(of: 1024) { try Task.checkCancellation() }
                        try value()
                        entries += 1
                        ends.append(i)
                        whitespace()
                        guard i < bytes.count else { throw invalid() }
                        if bytes[i] == 93 { break }
                        guard bytes[i] == 44 else { throw invalid() }
                        i += 1; whitespace()
                        guard i < bytes.count, bytes[i] != 93 else { throw invalid() }
                    }
                    guard i < bytes.count, bytes[i] == 93 else { throw invalid() }
                    framed = (start, i, ends)
                    i += 1
                } else { try value() }
                whitespace()
                guard i < bytes.count else { throw invalid() }
                if bytes[i] == 125 { i += 1; break }
                guard bytes[i] == 44 else { throw invalid() }
                i += 1
                whitespace()
                guard i < bytes.count, bytes[i] != 125 else { throw invalid() }
            }
            whitespace()
            guard i == bytes.count, let framed else { throw invalid() }
            return framed
        }
        (bodyStart, arrayEnd, entryEnds) = result
    }

    var count: Int { entryEnds.count }

    func batch(_ range: Range<Int>, from data: Data) -> Data {
        var result = Data(data[..<bodyStart])
        var start = bodyStart
        if range.lowerBound > 0 {
            // Framing already validated the separator between these two entries.
            start = entryEnds[range.lowerBound - 1]
            while data[start] != 44 { start += 1 }
            start += 1
        }
        result.append(data[start..<entryEnds[range.upperBound - 1]])
        result.append(data[arrayEnd...])
        return result
    }

    func prefix(_ count: Int, from data: Data) -> Data {
        var prefix = Data(data[..<bodyStart])
        if count > 0, !entryEnds.isEmpty {
            prefix.append(data[bodyStart..<entryEnds[min(count, entryEnds.count) - 1]])
        }
        prefix.append(data[arrayEnd...])
        return prefix
    }
}
