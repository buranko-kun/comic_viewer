import Foundation

/// Original compressed bytes, isolated to one open comic. No credentials, titles
/// or URLs are written. TemporaryWorkStore cleans abandoned runs after crashes.
actor OnlinePageBuffer {
    private let limit: Int
    private var folder: URL?
    private var entries: [String: (url: URL, size: Int)] = [:]
    private var order: [String] = []
    private(set) var bytes = 0
    private var closed = false

    init(limit: Int = 96 * 1024 * 1024) { self.limit = limit }

    deinit {
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    func close() {
        closed = true
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
        entries.removeAll()
        order.removeAll()
        bytes = 0
    }

    func shouldExtend(to key: String) -> Bool {
        !closed && entries[key] == nil && limit - bytes >= 8 * 1024 * 1024
    }

    func read(_ key: String) -> Data? {
        guard let entry = entries[key] else { return nil }
        guard let data = try? Data(contentsOf: entry.url), data.count == entry.size else {
            remove(key)
            return nil
        }
        order.removeAll { $0 == key }
        order.append(key)
        return data
    }

    private func remove(_ key: String) {
        guard let entry = entries.removeValue(forKey: key) else { return }
        try? FileManager.default.removeItem(at: entry.url)
        bytes -= entry.size
        order.removeAll { $0 == key }
    }

    @discardableResult
    func save(_ data: Data, key: String) -> Bool {
        guard !closed, !Task.isCancelled, !data.isEmpty, data.count <= limit else { return false }
        if entries[key] != nil { return true }
        if folder == nil { folder = try? TemporaryWorkStore.shared.makeURL(directory: true) }
        guard let folder else { return false }
        while bytes + data.count > limit || order.count >= 96 {
            guard let oldest = order.first else { return false }
            remove(oldest)
        }
        let url = folder.appendingPathComponent(UUID().uuidString)
        do { try data.write(to: url, options: .atomic) } catch { return false }
        entries[key] = (url, data.count)
        bytes += data.count
        order.append(key)
        return true
    }
}

struct PageReadAhead {
    private(set) var rapid = false
    private var previous: UInt64?
    private var streak = 0
    var depth: Int { streak >= 2 ? 15 : 12 }
    var concurrency: Int { 2 + streak }

    mutating func turn(at now: UInt64) {
        rapid = previous.map { now >= $0 && now - $0 < 350_000_000 } ?? false
        if let previous, now >= previous, now - previous < 1_500_000_000 {
            streak = min(2, streak + 1)
        } else {
            streak = 0
        }
        previous = now
    }
}
