import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Preferences (⌘,) — manage the catalog sources that populate the Online section. Add a
/// server URL, import a `.txt` of URLs, or remove sources. Changes re-query the servers.
struct SettingsView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(CatalogAggregator.self) private var aggregator
    @Environment(DownloadManager.self) private var downloads
    private var sources: CatalogSourceStore { aggregator.sourceStore }
    private var plugins: SourcePluginStore { aggregator.pluginStore }
    @State private var newURL = ""
    @State private var newPluginURL = ""
    @State private var note: String?
    @State private var sessionPlugin: SourcePlugin?
    @State private var settingsPlugin: SourcePlugin?
    @State private var developmentPlugin: SourcePlugin?

    @AppStorage("settings.selectedPane") private var selectedPane = "reader"
    typealias Pane = (id: String, title: String, icon: String, group: String)
    static let availablePanes: [Pane] = {
        var result: [Pane] = [
            ("appearance", "Appearance", "paintbrush", "General"),
            ("reader", "Reader", "book", "General"),
            ("library", "Library", "books.vertical", "Content"),
            ("sources", "Online Sources", "globe", "Content"),
            ("downloads", "Downloads", "arrow.down.circle", "Content"),
            ("storage", "Storage", "internaldrive", "Data"),
            ("backup", "Backup", "arrow.up.arrow.down", "Data"),
            ("sharing", "Sharing", "wifi", "Integrations"),
        ]
        #if ENABLE_TORRENTS
        result.append(("torrents", "Torrents", "arrow.triangle.2.circlepath", "Integrations"))
        #endif
        #if ENABLE_NOTION
        result.append(("notion", "Notion", "square.grid.2x2", "Integrations"))
        #endif
        return result
    }()
    private var panes: [Pane] { Self.availablePanes }

    @ViewBuilder private var refreshButton: some View {
        switch selectedPane {
        case "sources", "storage", "downloads":
            Button("Refresh", systemImage: "arrow.clockwise", action: refreshPane)
        #if ENABLE_TORRENTS
        case "torrents":
            Button("Refresh", systemImage: "arrow.clockwise", action: refreshPane)
        #endif
        #if ENABLE_NOTION
        case "notion":
            Button("Sync Now", systemImage: "arrow.clockwise", action: refreshPane)
        #endif
        default: EmptyView()
        }
    }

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
                refreshButton.buttonStyle(.plain).foregroundStyle(.secondary).padding(12)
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
                #if ENABLE_TORRENTS
                case "torrents": TorrentSettingsTab()
                #endif
                case "sharing": SharingTab()
                #if ENABLE_NOTION
                case "notion": NotionTrackerSettingsTab()
                #endif
                default: ReaderTab()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear {
            if !panes.contains(where: { $0.id == selectedPane }) { selectedPane = "reader" }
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
        case "sources": Task { await aggregator.loadRoots(refresh: true) }
        case "storage": StorageUtility.shared.scan(library: library)
        #if ENABLE_TORRENTS
        case "torrents": Task { await TorrentManager.shared.refreshStatuses() }
        #endif
        case "downloads": downloads.offlineStore.reload()
        #if ENABLE_NOTION
        case "notion": NotionTracker.shared.syncNow()
        #endif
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
                Task { await aggregator.refreshPlugin(plugin.id) }
            },
            develop: { developmentPlugin = $0 }, session: { sessionPlugin = $0 },
            configure: { settingsPlugin = $0 },
            updatePlugin: { plugin in
                Task {
                    do {
                        let updated = try await plugins.update(plugin)
                        note = "Updated \(updated.name) to v\(updated.version)."
                        await aggregator.refreshPlugin(updated.id)
                    } catch { note = "Couldn't update \(plugin.name): \(error.localizedDescription)" }
                }
            },
            removePlugin: { plugin in
                plugins.remove(plugin); note = plugins.lastError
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
                await aggregator.refreshPlugin(plugin.id)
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
                await aggregator.refreshPlugin(plugin.id)
            } catch {
                note = "Couldn't install plugin: \(error.localizedDescription)"
            }
        }
    }

    private func refresh() { Task { await aggregator.loadRoots() } }
}
