import Foundation

/// Wire models shared by the macOS server and iOS client. Keep page indexes zero-based here;
/// the Mac library converts its one-based local progress at the API boundary.
struct AppInfo: Codable, Equatable, Sendable {
    let name: String
    let version: String
}

struct LibraryLevel: Codable, Sendable {
    let groups: [GroupSummary]
    let comics: [ComicSummary]
    var scanning: Bool? = nil
}

struct GroupSummary: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let count: Int
}

struct ComicSummary: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let isArchive: Bool
    let pageCount: Int
    let progress: Progress?
    var opensCatalog: Bool? = nil
}

struct Progress: Codable, Hashable, Sendable {
    let index: Int
    let count: Int
}

struct PagesInfo: Codable, Sendable {
    let count: Int
    let progress: Progress?
}

struct CollectionsResponse: Codable, Sendable {
    let collections: [ServerCollection]
}

struct ServerCollection: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let items: [CollectionEntry]
}

struct CollectionEntry: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let kind: String
    let cover: String?
    let comicId: String?
    var opensCatalog: Bool? = nil
    let mustRead: Bool?
}

struct PairingResponse: Codable, Equatable, Sendable {
    let token: String
    let name: String
    let version: String
}
