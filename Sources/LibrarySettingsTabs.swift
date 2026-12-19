import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Preferences → Library: one-time maintenance to make comics stream fast.
struct LibraryTab: View {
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
struct DownloadsSettingsTab: View {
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
struct SharingTab: View {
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
