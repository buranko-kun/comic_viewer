import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct NotionTrackerSettingsTab: View {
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
