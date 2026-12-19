import Foundation

/// Resolve legacy saved links through their installed source, independently of loaded root pages.
/// An empty catalog can be a readable issue; a series catalog exposes its issues inside the app.
@MainActor
enum CollectionOpening {
    case comic(RemoteComic)
    case catalog(RemoteCatalog)
    case website(URL)

    static func resolve(_ item: CollectionItem, candidates: [RemoteComic], plugins: [SourcePlugin],
                        catalog: (SourcePlugin, URL) async throws -> RemoteCatalog) async throws -> Self {
        func installed(_ id: String) throws -> SourcePlugin {
            guard let plugin = plugins.first(where: { $0.id == id }) else {
                throw SourcePluginRuntime.PluginError.invalidPlugin("Install the source '\(id)' to open this saved comic in the app.")
            }
            guard plugin.enabled else {
                throw SourcePluginRuntime.PluginError.invalidPlugin("Enable the source '\(plugin.name)' to open this saved comic in the app.")
            }
            return plugin
        }
        if let comic = item.resolvedRemote(in: candidates) {
            if let id = comic.sourceID { _ = try installed(id) }
            return .comic(comic)
        }
        guard let page = item.page, let url = SourcePluginContract.httpURL(page) else {
            throw SourcePluginRuntime.PluginError.invalidResultDetail("The saved comic has no valid source link.")
        }
        guard let id = item.openingPluginID(in: plugins) else { return .website(url) }
        let plugin = try installed(id)
        let result = try await catalog(plugin, url)
        try Task.checkCancellation()
        if !result.comics.isEmpty || !result.childCatalogs.isEmpty || result.continuationURL != nil {
            return .catalog(result)
        }
        guard plugin.capabilities?.contains("read") == true else { throw SourcePluginRuntime.PluginError.invalidResult }
        return .comic(RemoteComic(id: item.id, title: item.title, description: nil,
            coverString: item.cover, series: nil, mirrors: item.mirrors.compactMap(URL.init(string:)),
            format: nil, metadata: [:], sourceName: item.source ?? plugin.name, sourceID: id,
            pageString: url.absoluteString, canRead: true))
    }
}
