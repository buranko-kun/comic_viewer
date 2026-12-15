import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Preferences (⌘,) — manage the catalog sources that populate the Online section. Add a
/// server URL, import a `.txt` of URLs, or remove sources. Changes re-query the servers.
struct SettingsView: View {
    private let sources = CatalogSourceStore.shared
    private let plugins = SourcePluginStore.shared
    @State private var newURL = ""
    @State private var newPluginURL = ""
    @State private var note: String?
    @State private var sessionPlugin: SourcePlugin?
    @State private var settingsPlugin: SourcePlugin?
    @State private var developmentPlugin: SourcePlugin?

    @AppStorage("settings.selectedPane") private var selectedPane = "reader"
    private let panes: [(id: String, title: String, icon: String, group: String)] = [
        ("appearance", "Appearance", "paintbrush", "General"),
        ("reader", "Reader", "book", "General"),
        ("library", "Library", "books.vertical", "Content"),
        ("sources", "Online Sources", "globe", "Content"),
        ("downloads", "Downloads", "arrow.down.circle", "Content"),
        ("storage", "Storage", "internaldrive", "Data"),
        ("backup", "Backup", "arrow.up.arrow.down", "Data"),
        ("sharing", "Sharing", "wifi", "Integrations"),
        ("torrents", "Torrents", "arrow.triangle.2.circlepath", "Integrations"),
        ("notion", "Notion", "square.grid.2x2", "Integrations")
    ]

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 20) {
                Text("Settings").font(.title2.weight(.semibold)).padding(.horizontal, 12).padding(.top, 12)
                ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(panes.enumerated()), id: \.element.id) { index, pane in
                        if index == 0 || panes[index - 1].group != pane.group {
                            Text(pane.group.uppercased()).font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 12).padding(.top, index == 0 ? 0 : 12).padding(.bottom, 3)
                        }
                        Button { selectedPane = pane.id } label: {
                            Label(pane.title, systemImage: pane.icon)
                                .font(.system(size: 13, weight: selectedPane == pane.id ? .medium : .regular))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(selectedPane == pane.id ? Color.white.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(selectedPane == pane.id ? .primary : .secondary)
                        .accessibilityAddTraits(selectedPane == pane.id ? .isSelected : [])
                    }
                }
                }
                Spacer(minLength: 0)
                if ["sources", "storage", "torrents", "downloads", "notion"].contains(selectedPane) {
                    Button(action: refreshPane) { Label(selectedPane == "notion" ? "Sync Now" : "Refresh", systemImage: "arrow.clockwise") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).padding(12)
                }
            }
            .padding(12).frame(width: 180).background(Color(white: 0.09))
            Divider()
            Group {
                switch selectedPane {
                case "appearance": AppearanceSettingsTab()
                case "sources": sourcesTab
                case "library": LibraryTab()
                case "storage": StorageView()
                case "backup": ReadingStateBackupTab()
                case "downloads": DownloadsSettingsTab()
                case "torrents": TorrentSettingsTab()
                case "sharing": SharingTab()
                case "notion": NotionTrackerSettingsTab()
                default: ReaderTab()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: 920, height: 660)
        .background(Color(white: 0.06))
        .tint(.white)
        .focusedSceneValue(\.sectionRefresh, SectionRefreshAction { refreshPane() })
        .sheet(item: $sessionPlugin) { plugin in
            SourcePluginSessionSheet(plugin: plugin)
        }
        .sheet(item: $settingsPlugin) { plugin in
            SourcePluginSettingsView(plugin: plugin)
        }
        .sheet(item: $developmentPlugin) { plugin in
            SourcePluginDevelopmentView(plugin: plugin)
        }
    }

    private func refreshPane() {
        switch selectedPane {
        case "sources": Task { await CatalogAggregator.shared.loadRoots(refresh: true) }
        case "storage": StorageUtility.shared.scan()
        case "torrents": Task { await TorrentManager.shared.refreshStatuses() }
        case "downloads": OfflineComicStore.shared.reload()
        case "notion": NotionTracker.shared.syncNow()
        default: break
        }
    }

    private var sourcesTab: some View {
        NativeSourcesSettingsPane(
            sources: sources.sources, plugins: plugins.plugins,
            newURL: $newURL, newPluginURL: $newPluginURL, note: note,
            add: addTyped, importText: importTxt, removeSource: remove,
            installURL: installPluginURL, installFile: installPluginFile,
            togglePlugin: { plugin, enabled in
                plugins.setEnabled(plugin.id, enabled: enabled)
                note = plugins.lastError
                Task { await CatalogAggregator.shared.refreshPlugin(plugin.id) }
            },
            develop: { developmentPlugin = $0 }, session: { sessionPlugin = $0 },
            configure: { settingsPlugin = $0 },
            updatePlugin: { plugin in
                Task {
                    do {
                        let updated = try await plugins.update(plugin)
                        note = "Updated \(updated.name) to v\(updated.version)."
                        await CatalogAggregator.shared.refreshPlugin(updated.id)
                    } catch { note = "Couldn't update \(plugin.name): \(error.localizedDescription)" }
                }
            },
            removePlugin: { plugin in
                plugins.remove(plugin); note = plugins.lastError
                CatalogAggregator.shared.invalidatePlugin(plugin.id)
            })
    }

    // MARK: Actions

    private func addTyped() {
        guard let url = CatalogSourceStore.makeURL(from: newURL) else { return }
        if sources.add(name: "", url: url) { newURL = ""; note = nil; refresh() }
    }

    private func remove(_ source: CatalogSource) { sources.remove(source); refresh() }

    private func importTxt() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .text]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let file = panel.url else { return }
        let added = sources.importTextFile(file)
        note = "Imported \(added) new source\(added == 1 ? "" : "s")."
        if added > 0 { refresh() }
    }

    private func installPluginURL() {
        guard let url = SourcePluginStore.makeURL(from: newPluginURL) else { return }
        note = "Installing plugin…"
        Task {
            do {
                let plugin = try await plugins.install(from: url)
                newPluginURL = ""
                note = "Installed \(plugin.name) v\(plugin.version)."
                await CatalogAggregator.shared.refreshPlugin(plugin.id)
            } catch {
                note = "Couldn't install plugin: \(error.localizedDescription)"
            }
        }
    }

    private func installPluginFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "js") ?? .plainText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let file = panel.url else { return }

        note = "Installing plugin…"
        Task {
            do {
                let plugin = try await plugins.install(localURL: file)
                note = "Installed \(plugin.name) v\(plugin.version)."
                await CatalogAggregator.shared.refreshPlugin(plugin.id)
            } catch {
                note = "Couldn't install plugin: \(error.localizedDescription)"
            }
        }
    }

    private func refresh() { Task { await CatalogAggregator.shared.loadRoots() } }
}

private struct AppearanceSettingsTab: View {
    @AppStorage("interface.showClock") private var showClock = false
    @AppStorage("interface.clockPosition") private var clockPosition = "right"

    var body: some View {
        NativeSettingsForm(title: "Appearance", rows: [
            .section("clock", "Clock"),
            .toggle("show-clock", "Show clock", $showClock),
            .choice("clock-position", "Position", $clockPosition, [("left", "Top left"), ("center", "Top center"), ("right", "Top right")]).disabled(!showClock),
            .note("clock-help", "Display the time only while reading. Its position follows the reading rotation.")
        ])
    }
}

/// Preferences → Reader: how comics open and display.
private struct ReaderTab: View {
    @State private var settings = ReaderSettings.shared

    var body: some View {
        @Bindable var s = settings
        return NativeSettingsForm(title: "Reader", rows: [
            .section("reading", "Reading"),
            .choice("reading-layout", "Reading mode", $s.readingLayout, ReaderSettings.ReadingLayout.allCases.map { ($0.rawValue, $0.label) }),
            .choice("default-view", "Default view", $s.defaultView, ReaderSettings.DefaultView.allCases.map { ($0.rawValue, $0.label) }),
            .choice("reading-direction", "Reading direction", $s.readingDirection, ReaderSettings.ReadingDirection.allCases.map { ($0.rawValue, $0.label) }),
            .toggle("fit-wide", "Fit wide pages to screen width", $s.fitWideToWidth).disabled(s.defaultView == .horizontal),
            .note("reading-help", "Continuous scroll stacks upright pages vertically. In Pages mode, Horizontal keeps pages upright and Vertical rotates portrait pages. Reading direction controls the horizontal arrow keys."),
            .section("timeline", "Timeline"),
            .toggle("show-timeline", "Show reading timeline", $s.showProgressBar),
            .choice("timeline-style", "Style", $s.timelineStyle, ReaderSettings.TimelineStyle.allCases.map { ($0.rawValue, $0.label) }).disabled(!s.showProgressBar),
            .choice("timeline-scope", "Scope", $s.timelineScope, ReaderSettings.TimelineScope.allCases.map { ($0.rawValue, $0.label) }).disabled(!s.showProgressBar),
            .toggle("chapter-markers", "Show chapter markers", $s.showChapterMarkers).disabled(!s.showProgressBar || s.timelineScope == .chapter),
            .note("timeline-help", "Minimal uses a thin track. Classic uses a larger progress bar. Chapter markers appear on issue and series timelines."),
            .section("history", "Reading history"),
            .value("reading-threshold", "Reading threshold", "30 seconds"),
            .value("progress-threshold", "With progress", "10 seconds · 3 pages"),
            .note("history-help", "Quick previews save your place without appearing in Recently Read. Only time with the app active counts.")
        ])
    }
}

/// Preferences → Backup: export/import the per-comic reading state stored by ComicViewer.
private struct ReadingStateBackupTab: View {
    @State private var note: String?
    @State private var showImportConfirmation = false
    @State private var pendingPlan: ReadingStateBackup.ImportPlan?

    var body: some View {
        var rows: [NativeSettingsRow] = [
            .note("backup-help", "Back up reading progress, chapters, and timestamps. Comic files and display settings are not included."),
            .button("backup-export", "Export…", exportBackup),
            .button("backup-import", "Import…", importBackup),
            .section("portable", "Portable across library moves"),
            .note("portable-help", "Exact comic paths are matched first. When a library root has moved, the backup uses the comic's relative path under the old root to find its new location.")
        ]
        if let note { rows.append(.note("backup-note", note)) }
        return NativeSettingsForm(title: "Reading state", rows: rows)
            .alert("Import Reading State?", isPresented: $showImportConfirmation) {
                Button("Cancel", role: .cancel) { pendingPlan = nil }
                Button("Import & Replace") { applyPendingImport() }
            } message: { Text(importConfirmationMessage) }
    }

    private var importConfirmationMessage: String {
        guard let plan = pendingPlan else { return "" }

        var lines = [
            "\(plan.items.count) saved comic state\(plan.items.count == 1 ? "" : "s") will be imported.",
            "Existing reading state for those comics will be replaced."
        ]

        if plan.remappedCount > 0 {
            lines.append("\(plan.remappedCount) will be remapped to the current library roots.")
        }
        if plan.ambiguous.count > 0 {
            lines.append("\(plan.ambiguous.count) will be skipped because multiple current paths matched.")
        }
        if plan.duplicateDestinations > 0 {
            lines.append("\(plan.duplicateDestinations) duplicate destination\(plan.duplicateDestinations == 1 ? "" : "s") will be skipped.")
        }

        return lines.joined(separator: "\n")
    }

    private func exportBackup() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "ComicViewer Reading State.json"
        panel.prompt = "Export"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let backup = ReadingStateBackup.makeExport()
            let data = try ReadingStateBackup.encode(backup)
            try data.write(to: url, options: .atomic)

            let count = backup.entries.count
            note = "Exported \(count) saved comic state\(count == 1 ? "" : "s")."
        } catch {
            note = "Export failed: \(error.localizedDescription)"
        }
    }

    private func importBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let data = try Data(contentsOf: url)
            let backup = try ReadingStateBackup.decode(data)
            pendingPlan = ReadingStateBackup.makeImportPlan(
                backup: backup,
                currentLibraryRoots: LibraryModel.shared.folders
            )
            showImportConfirmation = true
        } catch {
            note = "Import failed: \(error.localizedDescription)"
        }
    }

    private func applyPendingImport() {
        guard let pendingPlan else { return }
        let result = ReadingStateBackup.apply(pendingPlan)
        ComicFormatStore.shared.invalidate()
        self.pendingPlan = nil
        note = result.message
        LibraryModel.shared.rescan()
    }
}

/// Preferences → Library: one-time maintenance to make comics stream fast.
private struct LibraryTab: View {
    @State private var library = LibraryModel.shared
    @State private var comicVineKey = ComicVine.apiKey
    @State private var metadataRefresh = MetadataRefreshCoordinator.shared
    @AppStorage("collections.displayMode") private var collectionDisplayMode = CollectionDisplayMode.grid.rawValue
    @AppStorage("collections.order") private var collectionOrder = CollectionOrder.titleAscending.rawValue
    @AppStorage("collections.itemOrder") private var collectionItemOrder = CollectionItemOrder.added.rawValue
    @AppStorage("cards.textAlignment") private var cardTextAlignment = CardTextAlignment.left
    @AppStorage("cards.showChapterPageCount") private var showChapterPageCount = true
    @AppStorage("library.hideEmptyFolders") private var hideEmptyFolders = false

    private var archiveCount: Int { library.comics.filter(\.isArchive).count }

    var body: some View {
        var rows: [NativeSettingsRow] = [
            .section("folders", "Library folders"),
            .note("folders-help", "Folders containing your comics."),
            .toggle("hide-empty-folders", "Hide empty folders", $hideEmptyFolders),
            .note("empty-folders-help", "Hide folders with no supported comics, including empty subfolders. Files on disk are unchanged.")
        ]
        if library.folders.isEmpty { rows.append(.note("no-folders", "No folders yet.")) }
        for folder in library.folders {
            rows.append(.action("folder:" + folder.path, folder.lastPathComponent, detail: folder.path, button: "Remove", destructive: true) { library.removeFolder(folder) })
        }
        rows += [
            .button("add-folder", "Add Folder…", addFolder),
            .section("card-text", "Card text"),
            .choice("text-alignment", "Text alignment", $cardTextAlignment, CardTextAlignment.allCases.map { ($0.rawValue, $0.label) }, segmented: true),
            .toggle("chapter-page-count", "Show page counts in chapter titles", $showChapterPageCount),
            .section("collections", "Collections display"),
            .choice("collections-mode", "Show my collections as", $collectionDisplayMode, CollectionDisplayMode.allCases.map { ($0.rawValue, $0.label) }, segmented: true),
            .note("collections-help", collectionDisplayMode == CollectionDisplayMode.shelves.rawValue ? "Collections appear as horizontal shelves of comic covers. Select a collection title to open it." : "Collections appear as a grid. Open one to see all of its comics."),
            .choice("collection-order", "Collection order", $collectionOrder, CollectionOrder.allCases.map { ($0.rawValue, $0.label) }),
            .choice("comic-order", "Comic order", $collectionItemOrder, CollectionItemOrder.allCases.map { ($0.rawValue, $0.label) }),
            .note("ordering-help", "Recently read uses saved reading dates. Most progress sorts downloaded comics by their saved page position; reading counts are not tracked."),
            .section("loading", "Faster loading"),
            .toggle("auto-zip", "Automatically convert new comics to streamable ZIP", $library.autoConvertToZip),
            .note("auto-zip-help", "Converts newly added archives in the background. Existing comics can be converted using the button below."),
            .note("zip-help", "Convert CBR/RAR archives to ZIP for faster page loading. Page images are unchanged. Existing progress and chapters stay intact.")
        ]
        if let progress = library.normalizeProgress {
            rows.append(.progress("normalizing", "Converting \(progress.done) / \(progress.total) · \(progress.converted) rewritten", Double(progress.done) / Double(max(progress.total, 1))))
        } else {
            rows.append(.button("convert-zip", "Convert comics to streamable ZIP") { library.normalizeLibraryToZip() }.disabled(archiveCount == 0))
            rows.append(.note("archive-count", archiveCount == 0 ? "No archived comics in the library." : "\(archiveCount) archived comic\(archiveCount == 1 ? "" : "s") will be checked; only non-ZIP ones are rewritten."))
        }
        rows += [
            .section("metadata", "Online metadata"),
            .note("metadata-help", "Fetch missing ComicVine metadata and save it as ComicInfo.xml."),
            .field("comicvine-key", "ComicVine API key", Binding(get: { comicVineKey }, set: { comicVineKey = $0; ComicVine.apiKey = $0.trimmingCharacters(in: .whitespaces) }), secure: true),
            .value("key-status", "API key", ComicVine.hasKey ? "Configured" : "Not configured"),
            .note("refresh-help", "Refreshes comics already linked to a ComicVine volume. Comics without a saved link are left untouched."),
            .button("refresh-metadata", "Refresh Known") { metadataRefresh.refreshKnownMetadata() }.disabled(!ComicVine.hasKey || metadataRefresh.isRunning)
        ]
        if metadataRefresh.isRunning {
            rows.append(.progress("metadata-progress", metadataRefresh.summary + (metadataRefresh.currentTitle.map { " · \($0)" } ?? ""), Double(metadataRefresh.completed) / Double(max(metadataRefresh.total, 1))))
        } else if !metadataRefresh.summary.isEmpty { rows.append(.note("metadata-summary", metadataRefresh.summary)) }
        return NativeSettingsForm(title: "Library", rows: rows)
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add to Library"
        if panel.runModal() == .OK { panel.urls.forEach { library.addFolder($0) } }
    }
}

/// Preferences → Downloads: choose where online comics are written.
private struct DownloadsSettingsTab: View {
    @State private var destination = DownloadDestinationStore.shared

    var body: some View {
        var rows: [NativeSettingsRow] = [
            .value("destination-type", "Destination", destination.isCustom ? "Custom folder" : "Library (automatic)"),
            .note("destination-path", destination.displayName),
            .button("choose-destination", "Choose…") { destination.chooseFolder() },
            .note("destination-help", destination.isCustom ? "Custom folders disable automatic series filing." : "Automatic downloads use the first library folder."),
            .button("reveal-destination", "Open in Finder") { destination.openInFinder() }.disabled(!destination.isCustom && LibraryModel.shared.folders.isEmpty)
        ]
        if destination.isCustom { rows.append(.button("automatic-destination", "Use Library (automatic)") { destination.resetToAutomatic() }) }
        rows += [.section("queue", "Queue"), .note("queue-help", "Downloads continue in the background. Reopen the queue from the toolbar.")]
        return NativeSettingsForm(title: "Download destination", rows: rows)
    }
}

/// Preferences → Sharing: turn the LAN comic server on/off and show how a phone connects.
private struct SharingTab: View {
    @State private var server = ComicServer.shared
    var body: some View {
        var rows: [NativeSettingsRow] = [
            .note("sharing-help", "Serve this library to other devices on your local network (e.g. a phone). The device must be on the same Wi-Fi and enter the pairing code."),
            .toggle("sharing-enabled", "Share library over Wi-Fi", Binding(get: { server.isRunning || server.isStarting }, set: { server.enabled = $0 }))
        ]
        if server.isRunning {
            rows.append(.value("server-address", "Address", server.primaryURL ?? "—"))
            for ip in server.addresses.dropFirst() { rows.append(.value("address:" + ip, "Address", "https://\(ip):\(server.port)")) }
            rows += [
                .value("pairing-code", "Pairing code", server.pairingCode),
                .note("pairing-help", "Pair once on the phone; a session token is used afterward."),
                .value("server-port", "Port", String(server.port))
            ]
            rows += [
                .value("tls-fingerprint", "Certificate fingerprint", server.certificateFingerprint),
                .button("export-sharing-cert", "Export sharing certificate…") { server.exportCertificate() },
                .note("pairing-method", "On iPhone, choose this Mac under Nearby Macs, then compare its certificate fingerprint. Pairing codes expire after five minutes."),
                .value("opds-address", "OPDS address", (server.primaryURL ?? "") + "/opds"),
                .value("opds-password", "OPDS read-only password", server.opdsPassword),
                .note("opds-tls", "External OPDS readers must support HTTPS and trust this Mac's certificate.")
            ]
            for device in server.pairedDevices {
                rows.append(.button("revoke-" + device.id, "Disconnect " + (device.name ?? "device") + " (" + String(device.id.prefix(8)) + ")") {
                    server.revokeDevice(device.id)
                })
            }
            rows.append(.button("new-pairing-code", "New pairing code") { server.newPairingCode() })
            rows += [.button("regenerate-code", "Regenerate Pairing Code") { server.regeneratePairingCode() }, .note("regenerate-help", "This disconnects all paired devices.")]
        } else if server.isStarting {
            rows.append(.note("sharing-starting", "Starting encrypted sharing…"))
        } else {
            rows.append(.note("sharing-off", "Sharing is off."))
        }
        if let error = server.lastError {
            rows += [.note("sharing-error", error), .button("sharing-retry", "Retry sharing") { server.start() }]
        }
        return NativeSettingsForm(title: "Share over Wi-Fi", rows: rows)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(.caption.weight(.semibold)).frame(width: 90, alignment: .leading)
            Text(value).font(.caption).textSelection(.enabled)
        }
    }
}


private struct SourcePluginSettingsView: View {
    let plugin: SourcePlugin
    @Environment(\.dismiss) private var dismiss
    @State private var draft: [String: SourcePluginSettingValue] = [:]
    @State private var error: String?

    var body: some View {
        var rows: [NativeSettingsRow] = []
        for setting in plugin.settings ?? [] {
            switch setting.type.lowercased() {
            case "toggle", "bool", "boolean":
                rows.append(.toggle(setting.id, setting.title, Binding(get: { draft[setting.id]?.boolValue ?? false }, set: { draft[setting.id] = .bool($0) })))
            case "select", "picker":
                rows.append(.choice(setting.id, setting.title, stringBinding(for: setting), (setting.options ?? []).map { ($0, $0) }))
            default: rows.append(.field(setting.id, setting.title, stringBinding(for: setting)))
            }
            if let description = setting.description { rows.append(.note(setting.id + ":description", description)) }
        }
        if let error { rows.append(.note("settings-error", error).asError()) }
        return VStack(alignment: .leading, spacing: 12) {
            Text(plugin.name).font(.title2.weight(.semibold))
            NativeSettingsForm(title: "Source settings", rows: rows)
            HStack {
                Button("Reset to Defaults") { draft = Dictionary(uniqueKeysWithValues: (plugin.settings ?? []).map { ($0.id, $0.defaultValue) }) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    do {
                        try SourcePluginSettingsStore.shared.apply(draft, for: plugin)
                        Task { await CatalogAggregator.shared.refreshPlugin(plugin.id) }
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 520, height: 420)
        .onAppear { draft = Dictionary(uniqueKeysWithValues: (plugin.settings ?? []).map { ($0.id, SourcePluginSettingsStore.shared.value(for: plugin, key: $0.id)) }) }
    }

    private func stringBinding(for setting: SourcePluginSetting) -> Binding<String> {
        Binding(get: {
            switch draft[setting.id] ?? setting.defaultValue {
            case .string(let value): return value
            case .number(let value): return String(value)
            case .bool(let value): return String(value)
            }
        }, set: { value in
            if setting.type.lowercased() == "number", let number = Double(value) {
                draft[setting.id] = .number(number)
            } else { draft[setting.id] = .string(value) }
        })
    }
}

/// A single native scrolling form keeps clip-position changes out of SwiftUI's control/focus graph.
struct NativeSourcesSettingsPane: NSViewRepresentable {
    var sources: [CatalogSource]
    var plugins: [SourcePlugin]
    @Binding var newURL: String
    @Binding var newPluginURL: String
    var note: String?
    var add: () -> Void
    var importText: () -> Void
    var removeSource: (CatalogSource) -> Void
    var installURL: () -> Void
    var installFile: () -> Void
    var togglePlugin: (SourcePlugin, Bool) -> Void
    var develop: (SourcePlugin) -> Void
    var session: (SourcePlugin) -> Void
    var configure: (SourcePlugin) -> Void
    var updatePlugin: (SourcePlugin) -> Void
    var removePlugin: (SourcePlugin) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.makeView() }
    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.update()
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 700, height: proposal.height ?? 600)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: NativeSourcesSettingsPane
        private var previousSources: [CatalogSource]?
        private var previousPlugins: [SourcePlugin]?
        private let sourceRows = NSStackView()
        private let pluginRows = NSStackView()
        private let sourceField = NSTextField()
        private let pluginField = NSTextField()
        private let noteLabel = NSTextField(wrappingLabelWithString: "")
        private var addButton: NSButton!
        private var installButton: NSButton!
        private weak var scrollView: SourcesScrollView?

        init(parent: NativeSourcesSettingsPane) { self.parent = parent }

        func makeView() -> NSScrollView {
            let scroll = SourcesScrollView()
            scrollView = scroll
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            let document = FlippedView()
            document.autoresizingMask = [.width]
            scroll.documentView = document
            let width = document.widthAnchor.constraint(equalToConstant: scroll.frame.width)
            width.isActive = true
            scroll.documentWidth = width
            configureField(sourceField, placeholder: "https://server.example/catalog.json", label: "Catalog source URL")
            configureField(pluginField, placeholder: "https://github.com/user/repo/blob/main/source.js", label: "Source plugin URL")
            configureStack(sourceRows); configureStack(pluginRows)
            addButton = button("Add") { [weak self] in self?.parent.add() }
            installButton = button("Install") { [weak self] in self?.parent.installURL() }
            let feeds = stack([
                label("Catalog sources", size: 14, weight: .semibold),
                label("Catalog feeds used by the Online section.", secondary: true), sourceRows,
                row([sourceField, addButton]),
                button("Import from .txt…", symbol: "square.and.arrow.down") { [weak self] in self?.parent.importText() },
                label("One URL per line. Use Name | URL for a custom name.", secondary: true)
            ])
            let extensions = stack([
                label("Source plugins", size: 14, weight: .semibold),
                label("Add JavaScript source plugins without rebuilding the app.", secondary: true), pluginRows,
                row([pluginField, installButton]),
                button("Install local .js…", symbol: "doc.badge.plus") { [weak self] in self?.parent.installFile() },
                noteLabel,
                label("Plugins run as JavaScript. Install only from sources you trust.", secondary: true)
            ])
            noteLabel.font = .systemFont(ofSize: 12)
            noteLabel.textColor = .secondaryLabelColor
            let content = stack([label("Sources", size: 22, weight: .semibold), panel(feeds), panel(extensions)], spacing: 18)
            document.addSubview(content)
            scroll.stack = content
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 20),
                content.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -20),
                content.topAnchor.constraint(equalTo: document.topAnchor, constant: 20)
            ])
            update()
            return scroll
        }

        func update() {
            if previousSources != parent.sources {
                previousSources = parent.sources
                clear(sourceRows)
                if parent.sources.isEmpty { sourceRows.addArrangedSubview(label("No catalog sources yet.", secondary: true)) }
                for source in parent.sources {
                    let text = stack([label(source.name, weight: .medium), label(source.url.absoluteString, size: 11, secondary: true)], spacing: 2)
                    let remove = icon("trash", label: "Remove \(source.name)", destructive: true) { [weak self] in self?.parent.removeSource(source) }
                    let entry = row([text, remove])
                    sourceRows.addArrangedSubview(entry)
                    entry.widthAnchor.constraint(equalTo: sourceRows.widthAnchor).isActive = true
                }
            }
            if previousPlugins != parent.plugins {
                previousPlugins = parent.plugins
                clear(pluginRows)
                if parent.plugins.isEmpty { pluginRows.addArrangedSubview(label("No source plugins installed.", secondary: true)) }
                for plugin in parent.plugins {
                    let enabled = ActionSwitch()
                    enabled.state = plugin.enabled ? .on : .off
                    enabled.setAccessibilityLabel("Enable \(plugin.name)")
                    enabled.handler = { [weak self] value in self?.parent.togglePlugin(plugin, value) }
                    let text = stack([label(plugin.name, weight: .medium), label("\(plugin.id) · v\(plugin.version)", size: 11, secondary: true)], spacing: 2)
                    var controls: [NSView] = [enabled, text,
                        icon("hammer", label: "Develop and test \(plugin.name)") { [weak self] in self?.parent.develop(plugin) },
                        icon("safari", label: "Open browser session for \(plugin.name)") { [weak self] in self?.parent.session(plugin) }]
                    if !(plugin.settings ?? []).isEmpty {
                        controls.append(icon("gearshape", label: "Settings for \(plugin.name)") { [weak self] in self?.parent.configure(plugin) })
                    }
                    controls.append(icon("arrow.clockwise", label: "Update \(plugin.name)") { [weak self] in self?.parent.updatePlugin(plugin) })
                    controls.append(icon("trash", label: "Remove \(plugin.name)", destructive: true) { [weak self] in self?.parent.removePlugin(plugin) })
                    let entry = row(controls)
                    pluginRows.addArrangedSubview(entry)
                    entry.widthAnchor.constraint(equalTo: pluginRows.widthAnchor).isActive = true
                }
            }
            sync(sourceField, value: parent.newURL); sync(pluginField, value: parent.newPluginURL)
            updateValidation()
            noteLabel.stringValue = parent.note ?? ""
            noteLabel.isHidden = parent.note?.isEmpty != false
            scrollView?.needsLayout = true
        }

        func controlTextDidChange(_ notification: Notification) {
            if notification.object as? NSTextField === sourceField { parent.newURL = sourceField.stringValue }
            else if notification.object as? NSTextField === pluginField { parent.newPluginURL = pluginField.stringValue }
            updateValidation()
        }
        @objc private func submit(_ sender: NSTextField) {
            if sender === sourceField, addButton.isEnabled { parent.add() }
            else if sender === pluginField, installButton.isEnabled { parent.installURL() }
        }
        private func updateValidation() {
            addButton.isEnabled = CatalogSourceStore.makeURL(from: sourceField.stringValue) != nil
            installButton.isEnabled = SourcePluginStore.makeURL(from: pluginField.stringValue) != nil
        }
        private func configureField(_ field: NSTextField, placeholder: String, label: String) {
            field.placeholderString = placeholder
            field.setAccessibilityLabel(label)
            field.font = .systemFont(ofSize: 13)
            field.isEditable = true; field.isSelectable = true
            field.delegate = self; field.target = self; field.action = #selector(submit(_:))
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        private func sync(_ field: NSTextField, value: String) {
            guard field.stringValue != value else { return }
            field.stringValue = value
            field.currentEditor()?.string = value
        }
        private func label(_ text: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, secondary: Bool = false) -> NSTextField {
            let view = NSTextField(labelWithString: text)
            view.font = .systemFont(ofSize: size, weight: weight)
            view.textColor = secondary ? .secondaryLabelColor : .labelColor
            view.lineBreakMode = .byTruncatingMiddle
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return view
        }
        private func configureStack(_ view: NSStackView, spacing: CGFloat = 10) {
            view.orientation = .vertical; view.alignment = .leading; view.spacing = spacing
            view.setHuggingPriority(.defaultLow, for: .horizontal)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        private func stack(_ views: [NSView], spacing: CGFloat = 10) -> NSStackView {
            let view = NSStackView(views: views); configureStack(view, spacing: spacing)
            for child in views { child.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true }
            return view
        }
        private func row(_ views: [NSView]) -> NSStackView {
            let view = NSStackView(views: views)
            view.orientation = .horizontal; view.alignment = .centerY; view.distribution = .fill; view.spacing = 10
            view.translatesAutoresizingMaskIntoConstraints = false
            return view
        }
        private func panel(_ content: NSView) -> NSView {
            let view = NSView(); view.translatesAutoresizingMaskIntoConstraints = false
            view.wantsLayer = true; view.layer?.cornerRadius = 8
            view.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.035).cgColor
            view.layer?.borderColor = NSColor.white.withAlphaComponent(0.08).cgColor; view.layer?.borderWidth = 1
            view.addSubview(content)
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
                content.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
                content.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
                content.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14)
            ])
            return view
        }
        private func button(_ title: String, symbol: String? = nil, handler: @escaping () -> Void) -> NSButton {
            let button = ActionButton(frame: .zero)
            button.title = title
            button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            button.handler = handler; button.bezelStyle = .rounded
            if let symbol { button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil); button.imagePosition = .imageLeading }
            return button
        }
        private func icon(_ symbol: String, label: String, destructive: Bool = false, handler: @escaping () -> Void) -> NSButton {
            let button = self.button("", symbol: symbol, handler: handler)
            button.isBordered = false; button.imagePosition = .imageOnly
            button.toolTip = label; button.setAccessibilityLabel(label)
            button.contentTintColor = destructive ? .systemRed : .labelColor
            button.widthAnchor.constraint(equalToConstant: 24).isActive = true
            return button
        }
        private func clear(_ stack: NSStackView) {
            for view in stack.arrangedSubviews { stack.removeArrangedSubview(view); view.removeFromSuperview() }
        }
    }
    private final class SourcesScrollView: NSScrollView {
        weak var stack: NSStackView?
        var documentWidth: NSLayoutConstraint?
        var pendingOffset: NSPoint?
        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            documentWidth?.constant = newSize.width
            needsLayout = true
        }
        override func layout() {
            super.layout()
            guard let documentView, let stack else { return }
            let width = frame.width
            documentWidth?.constant = width
            if abs(documentView.frame.width - width) > 0.5 { documentView.setFrameSize(NSSize(width: width, height: documentView.frame.height)) }
            stack.layoutSubtreeIfNeeded()
            let height = max(contentView.bounds.height, stack.fittingSize.height + 40)
            if abs(documentView.frame.height - height) > 0.5 { documentView.setFrameSize(NSSize(width: width, height: height)) }
        }
    }

    private final class FlippedView: NSView { override var isFlipped: Bool { true } }
    private final class ActionButton: NSButton {
        var handler: (() -> Void)?
        override init(frame frameRect: NSRect) { super.init(frame: frameRect); target = self; action = #selector(run) }
        required init?(coder: NSCoder) { super.init(coder: coder); target = self; action = #selector(run) }
        @objc private func run() { handler?() }
    }
    private final class ActionSwitch: NSSwitch {
        var handler: ((Bool) -> Void)?
        override init(frame frameRect: NSRect) { super.init(frame: frameRect); target = self; action = #selector(run) }
        required init?(coder: NSCoder) { super.init(coder: coder); target = self; action = #selector(run) }
        @objc private func run() { handler?(state == .on) }
    }
}

/// Descriptions retain the existing bindings/actions; all scrolling controls are AppKit views.
struct NativeSettingsRow {
    enum Kind {
        case section, note, value(String)
        case toggle(Binding<Bool>)
        case choice(Binding<String>, [(String, String)], Bool)
        case field(Binding<String>, Bool, (() -> Void)?)
        case editor(Binding<String>)
        case button(() -> Void, Bool)
        case actionLine(String, String, () -> Void, Bool)
        case progress(Double?)
        case image(NSImage)
        case custom(CGFloat, () -> NSView, (NSView) -> Void)
        var signature: String {
            switch self {
            case .section: "section"
            case .note: "note"
            case .value: "value"
            case .toggle: "toggle"
            case .choice(_, _, let segmented): segmented ? "segments" : "choice"
            case .field(_, let secure, _): secure ? "secure" : "field"
            case .editor: "editor"
            case .button: "button"
            case .actionLine: "action"
            case .progress: "progress"
            case .image: "image"
            case .custom: "custom"
            }
        }
    }
    var id: String
    var title: String
    var kind: Kind
    var enabled = true
    var error = false
    func disabled(_ disabled: Bool) -> Self { var row = self; row.enabled = !disabled; return row }
    func asError() -> Self { var row = self; row.error = true; return row }
    static func section(_ id: String, _ title: String) -> Self { Self(id: id, title: title, kind: .section) }
    static func note(_ id: String, _ text: String) -> Self { Self(id: id, title: text, kind: .note) }
    static func value(_ id: String, _ title: String, _ value: String) -> Self { Self(id: id, title: title, kind: .value(value)) }
    static func toggle(_ id: String, _ title: String, _ binding: Binding<Bool>) -> Self { Self(id: id, title: title, kind: .toggle(binding)) }
    static func choice(_ id: String, _ title: String, _ binding: Binding<String>, _ options: [(String, String)], segmented: Bool = false) -> Self {
        Self(id: id, title: title, kind: .choice(binding, options, segmented))
    }
    static func choice<T: RawRepresentable>(_ id: String, _ title: String, _ binding: Binding<T>, _ options: [(String, String)], segmented: Bool = false) -> Self where T.RawValue == String {
        choice(id, title, Binding(get: { binding.wrappedValue.rawValue }, set: { if let value = T(rawValue: $0) { binding.wrappedValue = value } }), options, segmented: segmented)
    }
    static func field(_ id: String, _ title: String, _ binding: Binding<String>, secure: Bool = false, submit: (() -> Void)? = nil) -> Self { Self(id: id, title: title, kind: .field(binding, secure, submit)) }
    static func editor(_ id: String, _ title: String, _ binding: Binding<String>) -> Self { Self(id: id, title: title, kind: .editor(binding)) }
    static func button(_ id: String, _ title: String, destructive: Bool = false, _ action: @escaping () -> Void) -> Self { Self(id: id, title: title, kind: .button(action, destructive)) }
    static func action(_ id: String, _ title: String, detail: String, button: String, destructive: Bool = false, _ action: @escaping () -> Void) -> Self { Self(id: id, title: title, kind: .actionLine(detail, button, action, destructive)) }
    static func progress(_ id: String, _ title: String, _ value: Double? = nil) -> Self { Self(id: id, title: title, kind: .progress(value)) }
    static func image(_ id: String, _ title: String, _ image: NSImage) -> Self { Self(id: id, title: title, kind: .image(image)) }
    static func custom(_ id: String, height: CGFloat, make: @escaping () -> NSView, update: @escaping (NSView) -> Void) -> Self { Self(id: id, title: "", kind: .custom(height, make, update)) }
}

struct NativeSettingsForm: NSViewRepresentable {
    var title: String
    var rows: [NativeSettingsRow]
    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.makeView() }
    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.update()
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 700, height: proposal.height ?? 600)
    }
    final class Coordinator: NSObject, NSTextFieldDelegate, NSTextViewDelegate {
        var parent: NativeSettingsForm
        private let stack = NSStackView()
        private let heading = NSTextField(labelWithString: "")
        private var cache: [String: Entry] = [:]
        private var order: [String] = []
        private weak var scroll: FormScrollView?
        init(parent: NativeSettingsForm) { self.parent = parent }
        final class Entry {
            let kind: String
            let view: NSView
            var control: NSControl?
            var label: NSTextField?
            var detail: NSTextField?
            var textView: NSTextView?
            var progress: NSProgressIndicator?
            var custom: NSView?
            var customHeight: NSLayoutConstraint?
            var options: [(String, String)] = []
            init(kind: String, view: NSView) { self.kind = kind; self.view = view }
        }
        func makeView() -> NSScrollView {
            let scroll = FormScrollView()
            self.scroll = scroll
            scroll.drawsBackground = false; scroll.hasVerticalScroller = true
            scroll.clipsToBounds = true; scroll.contentView.clipsToBounds = true
            scroll.autohidesScrollers = true; scroll.scrollerStyle = .overlay
            let document = FlippedView(); document.autoresizingMask = [.width]
            scroll.documentView = document
            let width = document.widthAnchor.constraint(equalToConstant: scroll.frame.width)
            width.isActive = true; scroll.documentWidth = width
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 14
            stack.setHuggingPriority(.defaultLow, for: .horizontal)
            stack.translatesAutoresizingMaskIntoConstraints = false
            document.addSubview(stack); scroll.stack = stack
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 22),
                stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -22),
                stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 22)
            ])
            heading.font = .systemFont(ofSize: 22, weight: .semibold)
            update()
            return scroll
        }
        func update() {
            heading.stringValue = parent.title
            let offset = scroll?.contentView.bounds.origin ?? .zero
            let ids = parent.rows.map { $0.id + ":" + $0.kind.signature }
            if ids != order {
                for view in stack.arrangedSubviews { stack.removeArrangedSubview(view); view.removeFromSuperview() }
                if !parent.title.isEmpty { append(heading) }
                var kept: [String: Entry] = [:]
                for row in parent.rows {
                    let key = row.id + ":" + row.kind.signature
                    let entry = cache[key] ?? makeEntry(row)
                    kept[key] = entry; append(entry.view)
                }
                cache = kept; order = ids
            }
            for row in parent.rows {
                guard let entry = cache[row.id + ":" + row.kind.signature] else { continue }
                entry.control?.isEnabled = row.enabled
                entry.label?.stringValue = row.title
                entry.label?.textColor = row.error ? .systemRed : (row.enabled ? .labelColor : .secondaryLabelColor)
                switch row.kind {
                case .note: entry.label?.textColor = row.error ? .systemRed : .secondaryLabelColor
                case .value(let value): entry.detail?.stringValue = value
                case .toggle(let binding):
                    (entry.control as? NSButton)?.title = row.title
                    (entry.control as? NSButton)?.state = binding.wrappedValue ? .on : .off
                case .button: (entry.control as? NSButton)?.title = row.title
                case .choice(let binding, let options, let segmented):
                    if entry.options.map(\.0) != options.map(\.0) || entry.options.map(\.1) != options.map(\.1) {
                        if segmented, let control = entry.control as? NSSegmentedControl {
                            control.segmentCount = options.count
                            for (index, option) in options.enumerated() { control.setLabel(option.1, forSegment: index) }
                        } else if let control = entry.control as? NSPopUpButton {
                            control.removeAllItems(); control.addItems(withTitles: options.map(\.1))
                        }
                        entry.options = options
                    }
                    let index = options.firstIndex { $0.0 == binding.wrappedValue } ?? -1
                    if let control = entry.control as? NSSegmentedControl { control.selectedSegment = index }
                    else { (entry.control as? NSPopUpButton)?.selectItem(at: index) }
                case .field(let binding, _, _):
                    if let field = entry.control as? NSTextField, field.stringValue != binding.wrappedValue {
                        field.stringValue = binding.wrappedValue; field.currentEditor()?.string = binding.wrappedValue
                    }
                case .editor(let binding):
                    if let text = entry.textView, text.string != binding.wrappedValue { text.string = binding.wrappedValue }
                    entry.textView?.isEditable = row.enabled
                case .actionLine(let detail, let title, _, _):
                    entry.detail?.stringValue = detail
                    (entry.control as? NSButton)?.title = title
                    entry.control?.setAccessibilityLabel(title + " " + row.title)
                case .progress(let value):
                    let bar = entry.progress!
                    if bar.isIndeterminate != (value == nil) { bar.isIndeterminate = value == nil }
                    if let value { bar.stopAnimation(nil); bar.doubleValue = min(1, max(0, value)) }
                    else { bar.startAnimation(nil) }
                case .image(let image): (entry.custom as? NSImageView)?.image = image
                case .custom(let height, _, let update):
                    entry.customHeight?.constant = height
                    if let custom = entry.custom { update(custom) }
                default: break
                }
            }
            scroll?.pendingOffset = offset
            scroll?.needsLayout = true
        }
        private func append(_ view: NSView) {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        private func column(_ views: [NSView], spacing: CGFloat = 6) -> NSStackView {
            let view = NSStackView(views: views); view.orientation = .vertical; view.alignment = .leading; view.spacing = spacing
            view.translatesAutoresizingMaskIntoConstraints = false; view.setHuggingPriority(.defaultLow, for: .horizontal)
            for child in views { child.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true }
            return view
        }
        private func line(_ views: [NSView]) -> NSStackView {
            let view = NSStackView(views: views); view.orientation = .horizontal; view.alignment = .centerY
            view.distribution = .fill; view.spacing = 14; view.translatesAutoresizingMaskIntoConstraints = false
            return view
        }
        private func label(_ text: String, secondary: Bool = false, wrapping: Bool = false) -> NSTextField {
            let label = wrapping ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: secondary ? 12 : 13)
            label.textColor = secondary ? .secondaryLabelColor : .labelColor
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.setContentHuggingPriority(.defaultLow, for: .horizontal)
            return label
        }
        private func makeEntry(_ row: NativeSettingsRow) -> Entry {
            let title = label(row.title, wrapping: row.kind.signature == "note")
            func entry(_ view: NSView, control: NSControl? = nil, detail: NSTextField? = nil) -> Entry {
                let value = Entry(kind: row.kind.signature, view: view); value.label = title; value.control = control; value.detail = detail
                control?.identifier = NSUserInterfaceItemIdentifier(row.id)
                control?.setAccessibilityLabel(row.title)
                return value
            }
            switch row.kind {
            case .section:
                title.font = .systemFont(ofSize: 15, weight: .semibold)
                let rule = NSBox(); rule.boxType = .separator
                return entry(column([rule, title], spacing: 12))
            case .note: return entry(labelEntry(title, wrappingText: row.title))
            case .value:
                let value = label(""); value.isSelectable = true; value.alignment = .right
                value.setContentHuggingPriority(.defaultHigh, for: .horizontal)
                return entry(line([title, value]), detail: value)
            case .toggle:
                let control = NativeActionButton(checkboxWithTitle: row.title, target: nil, action: nil)
                control.handler = { [weak self] in self?.activate(row.id) }; control.wire()
                let result = entry(control, control: control); result.label = nil
                return result
            case .choice(_, _, let segmented):
                let control: NSControl = segmented ? NSSegmentedControl() : NSPopUpButton(frame: .zero, pullsDown: false)
                control.target = self; control.action = #selector(changed(_:))
                control.setContentHuggingPriority(.defaultHigh, for: .horizontal)
                control.widthAnchor.constraint(lessThanOrEqualToConstant: 400).isActive = true
                return entry(line([title, control]), control: control)
            case .field(_, let secure, _):
                let field: NSTextField = secure ? NSSecureTextField() : NSTextField()
                field.placeholderString = row.title; field.font = .systemFont(ofSize: 13)
                field.delegate = self; field.target = self; field.action = #selector(submit(_:))
                field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                return entry(column([title, field]), control: field)
            case .editor:
                let text = NSTextView()
                text.isRichText = false; text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
                text.isAutomaticQuoteSubstitutionEnabled = false; text.isAutomaticDashSubstitutionEnabled = false
                text.delegate = self; text.identifier = NSUserInterfaceItemIdentifier(row.id)
                text.setAccessibilityLabel(row.title); text.autoresizingMask = [.width]
                text.textContainer?.widthTracksTextView = true; text.isHorizontallyResizable = false
                let scroller = NSScrollView(); scroller.hasVerticalScroller = true; scroller.scrollerStyle = .overlay
                scroller.borderType = .bezelBorder; scroller.documentView = text
                scroller.heightAnchor.constraint(equalToConstant: 150).isActive = true
                let result = entry(column([title, scroller])); result.textView = text
                return result
            case .button(_, let destructive):
                let button = NativeActionButton(frame: .zero); button.title = row.title; button.bezelStyle = .rounded
                button.handler = { [weak self] in self?.activate(row.id) }; button.wire()
                if destructive { button.contentTintColor = .systemRed }
                let result = entry(button, control: button); result.label = nil; return result
            case .actionLine(let detail, let buttonTitle, _, let destructive):
                let subtitle = label(detail, secondary: true)
                subtitle.lineBreakMode = .byTruncatingMiddle; subtitle.isSelectable = true
                let text = column([title, subtitle], spacing: 2)
                let button = NativeActionButton(frame: .zero); button.title = buttonTitle; button.bezelStyle = .rounded
                button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
                button.handler = { [weak self] in self?.activate(row.id) }; button.wire()
                if destructive { button.contentTintColor = .systemRed }
                return entry(line([text, button]), control: button, detail: subtitle)
            case .progress:
                let progress = NSProgressIndicator(); progress.style = .bar; progress.minValue = 0; progress.maxValue = 1
                let result = entry(column([title, progress])); result.progress = progress; return result
            case .image(let image):
                let view = NSView(); let imageView = NSImageView(); imageView.image = image; imageView.imageScaling = .scaleProportionallyUpOrDown
                imageView.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(imageView)
                NSLayoutConstraint.activate([view.heightAnchor.constraint(equalToConstant: 150), imageView.centerXAnchor.constraint(equalTo: view.centerXAnchor), imageView.topAnchor.constraint(equalTo: view.topAnchor), imageView.heightAnchor.constraint(equalToConstant: 150), imageView.widthAnchor.constraint(equalToConstant: 150)])
                let result = entry(view); result.custom = imageView; return result
            case .custom(let height, let make, _):
                let view = make()
                let constraint = view.heightAnchor.constraint(equalToConstant: height); constraint.isActive = true
                let result = entry(view); result.custom = view; result.customHeight = constraint; return result
            }
        }
        private func labelEntry(_ field: NSTextField, wrappingText: String) -> NSView {
            // Keep one label instance for status updates and dynamic wrapping.
            field.isEditable = false; field.isSelectable = true; field.maximumNumberOfLines = 0
            field.cell?.wraps = true; field.cell?.isScrollable = false
            return field
        }
        private func row(_ id: String) -> NativeSettingsRow? { parent.rows.first { $0.id == id } }
        private func activate(_ id: String) {
            guard let row = row(id), row.enabled else { return }
            switch row.kind {
            case .button(let action, _): action()
            case .actionLine(_, _, let action, _): action()
            case .toggle(let binding):
                if let button = cache[id + ":toggle"]?.control as? NSButton { binding.wrappedValue = button.state == .on }
            default: break
            }
        }
        @objc private func changed(_ sender: NSControl) {
            guard let id = sender.identifier?.rawValue, let row = row(id), row.enabled,
                  case .choice(let binding, let options, _) = row.kind else { return }
            let index = (sender as? NSSegmentedControl)?.selectedSegment ?? (sender as? NSPopUpButton)?.indexOfSelectedItem ?? -1
            if options.indices.contains(index) { binding.wrappedValue = options[index].0 }
        }
        @objc private func submit(_ sender: NSTextField) {
            guard let id = sender.identifier?.rawValue, let row = row(id), row.enabled, case .field(_, _, let submit) = row.kind else { return }
            submit?()
        }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField, let id = field.identifier?.rawValue,
                  let row = row(id), row.enabled, case .field(let binding, _, _) = row.kind else { return }
            binding.wrappedValue = field.stringValue
        }
        func textDidChange(_ notification: Notification) {
            guard let text = notification.object as? NSTextView, let id = text.identifier?.rawValue,
                  let row = row(id), row.enabled, case .editor(let binding) = row.kind else { return }
            binding.wrappedValue = text.string
        }
    }
    private final class NativeActionButton: NSButton {
        var handler: (() -> Void)?
        func wire() { target = self; action = #selector(run) }
        @objc private func run() { handler?() }
    }
    private final class FlippedView: NSView { override var isFlipped: Bool { true } }
    private final class FormScrollView: NSScrollView {
        weak var stack: NSStackView?
        var documentWidth: NSLayoutConstraint?
        var pendingOffset: NSPoint?
        override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); documentWidth?.constant = newSize.width; needsLayout = true }
        override func layout() {
            super.layout()
            guard let documentView, let stack else { return }
            documentWidth?.constant = frame.width
            if documentView.frame.width != frame.width { documentView.setFrameSize(NSSize(width: frame.width, height: documentView.frame.height)) }
            stack.layoutSubtreeIfNeeded()
            let height = max(contentView.bounds.height, stack.fittingSize.height + 44)
            if abs(documentView.frame.height - height) > 0.5 { documentView.setFrameSize(NSSize(width: frame.width, height: height)) }
            if let offset = pendingOffset {
                pendingOffset = nil
                contentView.scroll(to: offset); reflectScrolledClipView(contentView)
            }
        }
    }
}


private struct NotionTrackerSettingsTab: View {
    @State private var tracker = NotionTracker.shared
    @AppStorage("notion.database") private var database = ""
    @State private var secret = ""
    @State private var metadataActivity: NotionSyncActivity?
    var body: some View {
        @Bindable var tracker = tracker
        var rows: [NativeSettingsRow] = [
            .value("notion-connection-status", "Connection", tracker.connection == nil ? "Not connected" : "Connected to Comics Tracker"),
            .section("notion-reading", "Reading sync"),
            .toggle("notion-automatic", "Sync reading automatically", $tracker.automatic).disabled(tracker.connection == nil || tracker.isBusy),
            .value("notion-pending", "Ready or waiting to retry", String(tracker.pendingCount)),
            .button("notion-sync", tracker.isBusy ? "Working…" : tracker.needsKeychainAccess ? "Unlock Notion and sync" : "Sync pending readings") { tracker.syncNow() }.disabled(tracker.connection == nil || tracker.isBusy),
            .note("notion-status", tracker.message),
            .section("notion-activity", "Comics")
        ]
        if tracker.activities.isEmpty {
            rows.append(.note("notion-empty", "No comics ready yet. Read for 30 active seconds, or 10 seconds across at least three pages, then turn a page or close the reader. Qualified comics appear here automatically."))
        } else {
            let activity = tracker.activities
            rows.append(.custom("notion-comic-list", height: min(280, CGFloat(activity.count) * 62 + 26), make: { NativeNotionActivityList() }, update: { view in
                (view as? NativeNotionActivityList)?.update(activity, onMetadata: { metadataActivity = $0 })
            }))
            rows.append(.button("notion-fill-metadata", "Fill missing metadata") { tracker.fillMissingMetadata() }.disabled(tracker.isBusy || tracker.connection == nil))
            rows.append(.note("notion-activity-help", "Ready to sync means the comic is queued. Synced confirms Notion accepted its reading status. Needs retry shows the error. The latest 500 completed updates are kept here."))
        }
        rows += [
            .note("notion-reading-help", "Brief previews are excluded. Reading becomes In progress. Reaching the final page during qualified reading becomes Done and adds Date Finished. Existing finished entries, credits, and relations are preserved."),
            .section("notion-connection", "Connection settings"),
            .field("notion-database", "Comics Tracker database link or ID", $database).disabled(tracker.isBusy || tracker.connection != nil),
            .field("notion-secret", "Notion connection secret", $secret, secure: true).disabled(tracker.isBusy),
            .note("notion-secret-help", "Create a developer connection in Notion and grant it access to Comics Tracker. The secret is stored in macOS Keychain."),
            .button("notion-create", "Open Notion connection settings") {
                NSWorkspace.shared.open(URL(string: "https://app.notion.com/developers/connections")!)
            },
            .button("notion-connect", tracker.connection == nil ? "Connect Comics Tracker" : "Reconnect") {
                Task { await tracker.connect(secret: secret, database: database); secret = "" }
            }.disabled(tracker.isBusy || secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || database.isEmpty),
            .button("notion-disconnect", "Disconnect", destructive: true) { Task { await tracker.disconnect() } }.disabled(tracker.connection == nil || tracker.isBusy)
        ]
        return NativeSettingsForm(title: "Notion", rows: rows)
            .sheet(item: $metadataActivity) { activity in NotionMetadataSheet(activity: activity) }
    }
}


private struct NotionMetadataSheet: View {
    let activity: NotionSyncActivity
    @Environment(\.dismiss) private var dismiss
    @State private var tracker = NotionTracker.shared
    @State private var metadata = NotionComicMetadata()
    @State private var query = ""
    @State private var issueNumber = ""
    @State private var volumes: [ComicVine.Volume] = []
    @State private var selectedVolume = ""
    @State private var apiKey = ""
    @State private var apiReady = ComicVine.hasKey
    @State private var working = true
    @State private var note: String?
    var body: some View {
        var rows: [NativeSettingsRow] = [
            .note("metadata-target", activity.title),
            .note("metadata-preserve", "Review the details below. Applying fills only empty Writer, Artist, Publisher, Series, and Issues fields in Notion."),
            .section("metadata-fields", "Comic metadata"),
            .field("metadata-writer", "Writer", $metadata.writer).disabled(working),
            .field("metadata-artist", "Artist", $metadata.artist).disabled(working),
            .field("metadata-publisher", "Publisher", $metadata.publisher).disabled(working),
            .field("metadata-series", "Series", $metadata.series).disabled(working),
            .field("metadata-issues", "Issues", $metadata.issues).disabled(working),
            .field("metadata-source", "Source", $metadata.sourceName).disabled(working),
            .field("metadata-source-url", "Source URL", $metadata.sourceURL).disabled(working),
            .section("metadata-lookup", "Find on Comic Vine"),
            .note("metadata-lookup-help", "Choose the matching series or collected edition. Enter an issue number for issue-specific credits; a single-issue edition can be matched without one.")
        ]
        if !apiReady {
            rows += [
                .field("metadata-api-key", "ComicVine API key", $apiKey, secure: true),
                .button("metadata-save-key", "Save API key") { ComicVine.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines); apiKey = ""; apiReady = ComicVine.hasKey }.disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty),
                .button("metadata-get-key", "Get a free ComicVine API key") { NSWorkspace.shared.open(URL(string: "https://comicvine.gamespot.com/api/")!) }
            ]
        }
        rows += [
            .field("metadata-query", "Search series or edition", $query).disabled(working),
            .field("metadata-issue-number", "Issue number (optional)", $issueNumber).disabled(working),
            .button("metadata-search", "Search Comic Vine") { Task { await search() } }.disabled(working || !apiReady || query.isEmpty)
        ]
        if !volumes.isEmpty {
            rows += [
                .choice("metadata-result", "Match", $selectedVolume, volumes.map { (String($0.id), $0.name + " · " + $0.subtitle) }).disabled(working),
                .button("metadata-fetch", "Load selected match") { Task { await fetch() } }.disabled(working || selectedVolume.isEmpty)
            ]
        }
        if let note { rows.append(.note("metadata-note", note)) }
        return VStack(spacing: 0) {
            NativeSettingsForm(title: "Metadata", rows: rows)
            Divider()
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Fill empty Notion fields") {
                    Task {
                        working = true
                        let success = await tracker.applyMetadata(metadata, to: activity)
                        working = false
                        if success { dismiss() } else { note = tracker.message }
                    }
                }.disabled(working || metadata.isEmpty || tracker.isBusy)
            }.padding(16)
        }.frame(width: 640, height: 640).preferredColorScheme(.dark)
        .task {
            metadata = await tracker.metadata(for: activity)
            query = metadata.series.isEmpty ? TitleCleaner.clean(activity.title) : metadata.series
            issueNumber = metadata.issues.hasPrefix("#") ? String(metadata.issues.dropFirst()) : ""
            note = metadata.isEmpty ? "No embedded metadata found. Search Comic Vine or enter reviewed details above." : "Loaded metadata from " + metadata.sourceName
            working = false
        }
    }
    private func search() async {
        working = true; defer { working = false }
        do {
            volumes = try await ComicVine.searchVolumes(query)
            selectedVolume = ""
            note = volumes.isEmpty ? "No matches found. Try a shorter series title." : "Choose the matching series or edition, then load its details."
        } catch { note = error.localizedDescription }
    }
    private func fetch() async {
        guard let id = Int(selectedVolume) else { return }
        working = true; defer { working = false }
        do {
            let info = try await ComicVine.trackerInfo(forVolume: id, issueNumber: issueNumber)
            metadata = NotionComicMetadata(info: info, source: "Comic Vine")
            note = metadata.writer.isEmpty && metadata.artist.isEmpty ? "Series details loaded. Enter an issue number to look up its writer and artists." : "Review the matched credits before filling the empty fields."
        } catch { note = error.localizedDescription }
    }
}
