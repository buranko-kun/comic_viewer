import Observation
import XCTest
@testable import ComicViewer

@MainActor
final class SourcePluginStoreTests: XCTestCase {
    func testRemoteTransportRejectsHTTPAndEmbeddedCredentials() async throws {
        XCTAssertTrue(SourcePluginStore.isSecureRemoteURL(URL(string: "https://example.com/plugin.js")!))
        for raw in ["http://example.com/plugin.js", "https://user:secret@example.com/plugin.js", "file:///tmp/a.js"] {
            XCTAssertFalse(SourcePluginStore.isSecureRemoteURL(URL(string: raw)!))
        }
        let store = SourcePluginStore()
        do {
            _ = try await store.install(from: URL(string: "http://127.0.0.1/plugin.js")!)
            XCTFail("Insecure installation must be rejected before fetching")
        } catch SourcePluginStoreError.invalidURL {}
    }

    private func manifest(_ id: String = "fixture.source") throws -> SourcePluginManifest {
        try JSONDecoder().decode(SourcePluginManifest.self, from: Data("""
        {"id":"\(id)","name":"Fixture","version":"1.0"}
        """.utf8))
    }

    func testRemovingDisabledPluginsLeavesActiveCatalogsAlone() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var changes: [String] = []
        let store = SourcePluginStore(baseDirectory: root, validate: { try self.manifest($0) },
                                      didChange: { changes.append($0) })
        let active = try await store.install(script: "fixture.active", sourceURL: root)
        for id in ["fixture.one", "fixture.two", "fixture.three"] {
            try await store.install(script: id, sourceURL: root)
            store.setEnabled(id, enabled: false)
        }
        let disabled = store.plugins.filter { !$0.enabled }
        let catalogs = CatalogAggregator(cacheDirectory: root, pluginStore: store)
        changes.removeAll()
        withObservationTracking {
            _ = store.enabledPlugins
        } onChange: {
            XCTFail("Inactive edits should not wake active catalog observers")
        }
        for plugin in disabled {
            store.remove(plugin)
            XCTAssertNil(store.lastError)
            XCTAssertNil(store.script(for: plugin))
            catalogs.invalidatePlugin(plugin.id)
        }
        XCTAssertEqual(changes, disabled.map(\.id))
        XCTAssertEqual(catalogs.revision, 0)
        XCTAssertTrue(catalogs.sourceRevisions.isEmpty)
        XCTAssertEqual(store.enabledPlugins, [active])
        XCTAssertEqual(store.script(for: active), active.id)
        let restored = SourcePluginStore(baseDirectory: root)
        XCTAssertEqual(restored.enabledPlugins.map(\.id), [active.id])
        XCTAssertEqual(restored.plugins.count, 1)
    }

    func testOnlySelectedPluginInvalidatesBrowseSearch() {
        let state = BrowseState()
        state.selectedSourceKey = "plugin:fixture.active"
        state.searchResults = []
        let revision = state.revision
        state.invalidatePlugin("fixture.other")
        XCTAssertEqual(state.revision, revision)
        XCTAssertNotNil(state.searchResults)
        state.invalidatePlugin("fixture.active")
        XCTAssertEqual(state.revision, revision + 1)
        XCTAssertNil(state.searchResults)
    }

    func testReloadChangesHashAndPreservesEnabledState() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = try manifest()
        let store = SourcePluginStore(baseDirectory: root, validate: { _ in manifest }, didChange: { _ in })
        let source = root.appendingPathComponent("working.js")
        let original = try await store.install(script: "original", sourceURL: source)
        store.setEnabled(original.id, enabled: false)
        let changed = try await store.install(script: "changed", sourceURL: source, expectedID: original.id)
        XCTAssertNotEqual(original.scriptHash, changed.scriptHash)
        XCTAssertFalse(changed.enabled)
        XCTAssertEqual(store.script(for: changed), "changed")
        let restored = SourcePluginStore(baseDirectory: root, validate: { _ in manifest }, didChange: { _ in })
        XCTAssertEqual(restored.plugins.first?.scriptHash, changed.scriptHash)
    }

    func testIncrementalPluginUpgradeCarriesItsCatalogBaselineAcrossScriptHashes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = try JSONDecoder().decode(SourcePluginManifest.self, from: Data(
            #"{"id":"fixture.source","name":"Fixture","version":"1","capabilities":["incremental-catalog"]}"#.utf8))
        let store = SourcePluginStore(baseDirectory: root, validate: { _ in manifest }, didChange: { _ in })
        let original = try await store.install(script: "old", sourceURL: root.appendingPathComponent("source.js"))
        let cache = CatalogSnapshotCache(directory: root.appendingPathComponent("catalog-snapshots"))
        let catalog = RemoteCatalog(name: "Baseline", sourceURL: URL(string: "https://fixture.invalid/catalog")!,
            comics: [], childCatalogs: [], lastSyncedAt: 1234)
        await cache.save(catalog, key: CatalogSnapshotCache.pluginKey(original, settings: "{}"))
        let updated = try await store.install(script: "new", sourceURL: original.sourceURL)
        let carried = await cache.load(key: CatalogSnapshotCache.pluginKey(updated, settings: "{}"), allowStale: true)
        XCTAssertEqual(carried?.name, "Baseline")
        XCTAssertEqual(carried?.lastSyncedAt, 1234)
    }

    func testIdentityChangeDoesNotReplaceInstalledPlugin() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try manifest(), b = try manifest("other.source")
        let store = SourcePluginStore(baseDirectory: root, validate: { $0 == "old" ? a : b }, didChange: { _ in })
        let installed = try await store.install(script: "old", sourceURL: root.appendingPathComponent("source.js"))
        do {
            _ = try await store.install(script: "new", sourceURL: installed.sourceURL, expectedID: installed.id)
            XCTFail("Identity change should fail")
        } catch {}
        XCTAssertEqual(store.plugins, [installed])
        XCTAssertEqual(store.script(for: installed), "old")
    }

    func testRegistryWriteFailurePreservesOldScriptAndMemory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = try manifest()
        let store = SourcePluginStore(baseDirectory: root, validate: { _ in manifest }, didChange: { _ in })
        let original = try await store.install(script: "old", sourceURL: root.appendingPathComponent("source.js"))
        let registry = root.appendingPathComponent("source-plugins.json")
        try FileManager.default.removeItem(at: registry)
        try FileManager.default.createDirectory(at: registry, withIntermediateDirectories: true)
        do {
            _ = try await store.install(script: "new", sourceURL: original.sourceURL)
            XCTFail("Writing over a directory should fail")
        } catch {}
        XCTAssertEqual(store.plugins, [original])
        XCTAssertEqual(store.script(for: original), "old")
    }

    func testSettingsApplyRejectsInvalidValueWithoutChangingMemory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let setting = SourcePluginSetting(id: "flag", title: "Flag", description: nil, type: "bool", defaultValue: .bool(false), options: nil)
        let plugin = SourcePlugin(id: "test", name: "Test", version: "1", homepage: nil, description: nil,
                                  tags: nil, capabilities: nil, settings: [setting], sourceURL: root,
                                  fileName: "test.js", installedAt: Date(), enabled: true)
        let store = SourcePluginSettingsStore(baseDirectory: root, didChange: { _ in })
        try store.apply(["flag": .bool(true)], for: plugin)
        XCTAssertThrowsError(try store.apply(["flag": .string("wrong")], for: plugin))
        XCTAssertEqual(store.value(for: plugin, key: "flag"), .bool(true))
        let restored = SourcePluginSettingsStore(baseDirectory: root, didChange: { _ in })
        XCTAssertEqual(restored.value(for: plugin, key: "flag"), .bool(true))
    }
    func testChangedSettingTypeFallsBackToNewDefault() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func plugin(_ type: String, _ value: SourcePluginSettingValue) -> SourcePlugin {
            SourcePlugin(id: "fixture", name: "Fixture", version: "1", homepage: nil, description: nil,
                tags: nil, capabilities: nil,
                settings: [SourcePluginSetting(id: "value", title: "Value", description: nil, type: type, defaultValue: value, options: nil)],
                sourceURL: root, fileName: "test.js", installedAt: Date(), enabled: true)
        }
        let store = SourcePluginSettingsStore(baseDirectory: root, didChange: { _ in })
        try store.apply(["value": .string("old")], for: plugin("string", .string("default")))
        XCTAssertEqual(store.value(for: plugin("bool", .bool(false)), key: "value"), .bool(false))
    }

}
