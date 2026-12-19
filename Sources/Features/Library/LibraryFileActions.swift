import AppKit

@MainActor
struct LibraryFileActions {
    let library: LibraryModel

    func addFolders() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add to Library"
        if panel.runModal() == .OK { panel.urls.forEach { library.addFolder($0) } }
    }

    func draggedURL(_ value: String) -> URL? {
        if let item = CollectionItem.fromDrag(value), item.kind == .library, let path = item.path { return URL(fileURLWithPath: path) }
        guard let url = URL(string: value), url.isFileURL else { return nil }
        return url
    }

    func rename(_ url: URL) {
        guard let name = OrganizationPrompt.name(title: "Rename", value: url.lastPathComponent) else { return }
        OrganizationPrompt.perform {
            try LibraryModel.validateName(name)
            try library.relocate(url, to: url.deletingLastPathComponent().appendingPathComponent(name))
        }
    }

    private func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.canCreateDirectories = true; panel.allowsMultipleSelection = false
        panel.prompt = "Choose Folder"
        return panel.runModal() == .OK ? panel.url : nil
    }

    func moveToFolder(_ source: URL) {
        guard let parent = chooseFolder() else { return }
        move(source, into: parent)
    }

    func newFolder(in parent: URL?) {
        guard let parent = parent ?? (library.folders.count == 1 ? library.folders.first : chooseFolder()),
              let name = OrganizationPrompt.name(title: "New Folder") else { return }
        OrganizationPrompt.perform { _ = try library.createSubfolder(named: name, in: parent) }
    }

    func groupTogether(_ source: URL, _ target: URL) {
        guard let name = OrganizationPrompt.name(title: "New Folder for These Comics") else { return }
        OrganizationPrompt.perform {
            let folder = try library.createSubfolder(named: name, in: target.deletingLastPathComponent())
            try Self.group(source, target, inNewFolder: folder) { from, to in
                try library.relocate(from, to: to)
            }
        }
    }

    func move(_ source: URL, into folder: URL) {
        OrganizationPrompt.perform {
            try library.relocate(source, to: folder.appendingPathComponent(source.lastPathComponent))
        }
    }

    /// Only remove the newly created folder if rollback left it empty.
    static func group(_ source: URL, _ target: URL, inNewFolder folder: URL,
                      relocate: (URL, URL) throws -> Void) throws {
        let moved = folder.appendingPathComponent(source.lastPathComponent)
        do {
            try relocate(source, moved)
            do {
                try relocate(target, folder.appendingPathComponent(target.lastPathComponent))
            } catch {
                try relocate(moved, source)
                throw error
            }
        } catch {
            if (try? FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty) == true {
                try? FileManager.default.removeItem(at: folder)
            }
            throw error
        }
    }
}
