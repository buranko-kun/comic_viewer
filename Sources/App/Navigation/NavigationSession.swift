import Foundation

struct NavigationSnapshot: Codable, Equatable {
    var route: AppRouter.Route
    var path: [URL]
    var comic: Comic?
    var comicOrigin: AppRouter.ReaderOrigin
    var collection: String?
    var smartCollection: String?
    var localQuery: String
    var collectionQuery: String
}

struct NavigationArchive: Codable {
    var current: NavigationSnapshot
    var local: NavigationSnapshot?
    var back: [NavigationSnapshot]
    var forward: [NavigationSnapshot]
}

extension NavigationArchive {
    static func load(from defaults: UserDefaults?) -> Self? {
        guard let data = defaults?.data(forKey: "navigation.lastView") else { return nil }
        let decoder = JSONDecoder()
        if let archive = try? decoder.decode(Self.self, from: data) { return archive }
        // Older versions saved only the visible screen.
        guard let saved = try? decoder.decode(NavigationSnapshot.self, from: data) else { return nil }
        return Self(current: saved, local: nil, back: [], forward: [])
    }

    func save(to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: "navigation.lastView")
    }
}

struct NavigationStore {
    let defaults: UserDefaults

    var queries: [String: String] {
        get { defaults.dictionary(forKey: "navigation.collectionQueries") as? [String: String] ?? [:] }
        nonmutating set { defaults.set(newValue, forKey: "navigation.collectionQueries") }
    }

    func load() -> NavigationArchive? { NavigationArchive.load(from: defaults) }
    func save(_ archive: NavigationArchive) { archive.save(to: defaults) }
}
