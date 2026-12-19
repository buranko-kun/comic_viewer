import Foundation

struct NotionTrackerConnection: Codable, Equatable, Sendable {
    let databaseID: String
    let dataSourceID: String
    let titleProperty: String
}

struct NotionReadingEvent: Codable, Equatable, Sendable {
    let comicKey: String
    let title: String
    let series: String?
    let dataSourceID: String
    let finishedAt: Date?
    var status: String { finishedAt == nil ? "In progress" : "Done" }
    var queueID: String { dataSourceID + "|" + comicKey }

    static func make(key: String, title: String, series: String?, dataSourceID: String,
                     state: ComicState, now: Date = Date()) -> Self? {
        guard state.readingQualified == true, let index = state.lastIndex, index >= 0 else { return nil }
        let finished = state.pageCount.map { $0 > 0 && index >= $0 - 1 } ?? false
        return Self(comicKey: key, title: title, series: series, dataSourceID: dataSourceID,
                    finishedAt: finished ? now : nil)
    }
}

struct NotionComicMetadata: Codable, Equatable, Sendable {
    var writer = ""
    var artist = ""
    var publisher = ""
    var series = ""
    var issues = ""
    var sourceName = ""
    var sourceURL = ""
    var isEmpty: Bool { [writer, artist, publisher, series, issues].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
    init() { }
    init(info: ComicInfo, source: String = "ComicInfo.xml") {
        writer = info.writer ?? ""
        var seen = Set<String>()
        artist = [info.penciller, info.inker, info.colorist].compactMap { $0 }.flatMap { $0.split(separator: ",") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ", ")
        publisher = info.publisher ?? ""
        if info.imprint?.caseInsensitiveCompare("Vertigo") == .orderedSame { publisher = "Vertigo" }
        series = info.series ?? ""
        issues = info.number.flatMap { $0.isEmpty ? nil : ($0.hasPrefix("#") ? $0 : "#" + $0) } ?? ""
        sourceName = source; sourceURL = info.web ?? ""
    }
    var fields: [(String, String)] { [("Writer", writer), ("Artist", artist), ("Publisher", publisher), ("Series", series), ("Issues", issues)] }
}

struct NotionSyncActivity: Codable, Equatable, Identifiable, Sendable {
    enum State: String, Codable, Sendable {
        case ready, syncing, synced, failed
    }
    let id: String
    let title: String
    let readingStatus: String
    var state: State
    var updatedAt: Date?
    var error: String?
    var pageID: String?
    var metadataStatus: String? = nil
    var retryAfter: Date? = nil
    var failureCount: Int? = nil
    init(event: NotionReadingEvent, state: State, date: Date? = Date(), error: String? = nil, pageID: String? = nil) {
        self.init(id: event.queueID, title: event.title, readingStatus: event.status, state: state, date: date, error: error, pageID: pageID)
    }
    init(id: String, title: String, readingStatus: String, state: State, date: Date?, error: String? = nil, pageID: String? = nil) {
        self.id = id; self.title = title; self.readingStatus = readingStatus; self.state = state
        updatedAt = date; self.error = error; self.pageID = pageID
    }
}
