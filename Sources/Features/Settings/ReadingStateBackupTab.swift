import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Preferences → Backup: export/import the per-comic reading state stored by ComicViewer.
struct ReadingStateBackupTab: View {
    @Environment(LibraryModel.self) private var library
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
                currentLibraryRoots: library.folders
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
        library.rescan()
    }
}
