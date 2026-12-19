import SwiftUI
import AppKit

struct DeleteFolderSheet: View {
    let group: LibraryGroup
    let onCancel: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Delete folder “\(group.name)”?").font(.headline)
            Text("This folder and everything inside it will be moved to the Trash, including all issues and subfolders.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(group.url.path).font(.caption).foregroundStyle(.secondary)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
                Button("Move to Trash", role: .destructive, action: onDelete)
            }
        }
        .padding(20).frame(width: 440)
    }
}

/// Confirms removing a comic from the library, with an opt-in to also delete the file from disk.
struct DeleteComicSheet: View {
    let comic: Comic
    let onCancel: () -> Void
    let onDelete: (_ fromDisk: Bool) -> Void
    @State private var alsoDeleteFile = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Delete “\(comic.title)”?").font(.headline)
            Text(alsoDeleteFile
                 ? "The comic will be removed from your library and its file moved to the Trash."
                 : "The comic will be removed from your library. The file stays on disk — it just "
                   + "won't be shown until you add it back.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Also delete the file from disk (moves it to the Trash)", isOn: $alsoDeleteFile)
                .toggleStyle(.checkbox)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
                Button(alsoDeleteFile ? "Delete File" : "Remove", role: .destructive) {
                    onDelete(alsoDeleteFile)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

/// Reset progress, with an explicit opt-in to erase chapter markers as well.
struct ResetReadingSheet: View {
    let title: String
    var includesFolder = false
    let onReset: (Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var resetChapters = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Reset reading for \(title)?")
                .font(.headline)
            Text("Reading progress and its Continue Reading / Recently Read entries will be cleared. Chapter markers are kept unless you select the option below.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if includesFolder {
                Text("Applies to every comic in this folder and its subfolders.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Text("Local covers will be refreshed from the current first page.")
                .font(.callout).foregroundStyle(.secondary)
            Toggle("Also reset chapter markers", isOn: $resetChapters)
                .toggleStyle(.checkbox)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Reset Reading", role: .destructive) {
                    onReset(resetChapters)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}


enum HomeSection: String, CaseIterable, Identifiable {
    case continueReading, upNext, recentlyAdded, pinned, rediscover, recentlyRead
    var id: String { rawValue }
    var kind: SmartCollectionKind? { SmartCollectionKind(rawValue: rawValue) }
    var title: String { kind?.title ?? "Pinned Collections" }

    static func ordered(_ saved: String) -> [HomeSection] {
        var seen = Set<HomeSection>()
        return (saved.split(separator: ",").compactMap { HomeSection(rawValue: String($0)) } + allCases)
            .filter { seen.insert($0).inserted }
    }

    static func moving(_ section: HomeSection, by offset: Int, in saved: String) -> String {
        var order = ordered(saved)
        guard let from = order.firstIndex(of: section), order.indices.contains(from + offset) else { return saved }
        order.swapAt(from, from + offset)
        return order.map(\.rawValue).joined(separator: ",")
    }
}

struct HomeCustomizationView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("home.hiddenShelves") private var hidden = ""
    @AppStorage("home.shelfOrder") private var savedOrder = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Customize Home").font(.title2.bold())
            Text("Choose which shelves appear and arrange their order.")
                .foregroundStyle(.secondary)
            let order = HomeSection.ordered(savedOrder)
            ForEach(Array(order.enumerated()), id: \.element.id) { index, section in
                HStack {
                    Toggle(section.title, isOn: Binding(get: {
                        !hidden.split(separator: ",").contains(Substring(section.rawValue))
                    }, set: { visible in
                        var values = Set(hidden.split(separator: ",").map(String.init))
                        if visible { values.remove(section.rawValue) } else { values.insert(section.rawValue) }
                        hidden = values.sorted().joined(separator: ",")
                    }))
                    Spacer()
                    Button { savedOrder = HomeSection.moving(section, by: -1, in: savedOrder) } label: {
                        Image(systemName: "arrow.up")
                    }.disabled(index == 0).help("Move \(section.title) up")
                    Button { savedOrder = HomeSection.moving(section, by: 1, in: savedOrder) } label: {
                        Image(systemName: "arrow.down")
                    }.disabled(index == order.count - 1).help("Move \(section.title) down")
                }
            }
            HStack {
                Button("Restore Defaults") { hidden = ""; savedOrder = "" }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }.padding(.top, 8)
        }.padding(24).frame(width: 430).preferredColorScheme(.dark)
    }
}
