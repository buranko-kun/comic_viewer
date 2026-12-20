import SwiftUI
import AppKit
import CoreGraphics

// MARK: - Add-to-collection menu (used in .contextMenu on cards)

/// A submenu listing collections (with a check for membership) plus "New Collection…". Toggling
/// adds/removes the item; "New Collection…" sets `pendingNew` so the host view can prompt a name.
struct AddToCollectionMenu: View {
    let item: CollectionItem
    @Binding var pendingNew: CollectionItem?
    @Environment(CollectionStore.self) private var store

    var body: some View {
        Menu("Add to Collection") {
            ForEach(store.collections.filter { $0.readingOrder == nil }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { col in
                Button {
                    store.toggle(item, in: col.id)
                } label: {
                    if store.contains(item, in: col.id) {
                        Label(col.name, systemImage: "checkmark")
                    } else {
                        Text(col.name)
                    }
                }
            }
            if !store.collections.isEmpty { Divider() }
            Button("New Collection…") { pendingNew = item }
        }
    }
}

struct AddToReadingListMenu: View {
    let entry: ReadingListEntry
    @Environment(CollectionStore.self) private var store
    var body: some View {
        if store.collections.contains(where: { $0.readingOrder != nil }) {
            Menu("Add to Reading List") {
                ForEach(store.collections.filter { $0.readingOrder != nil }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { list in
                    Button(list.name) {
                        var entries = list.readingOrder ?? []
                        var copy = entry
                        copy.id = UUID().uuidString
                        entries.append(copy)
                        store.setReadingOrder(entries, in: list.id)
                    }
                }
            }
        }
    }
}

/// Sheet to name a new collection; if `item` is set, it's added to the new collection.
struct NewCollectionSheet: View {
    let item: CollectionItem?
    var additionalItems: [CollectionItem] = []
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var saveError: String?
    @Environment(CollectionStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Collection").font(.headline)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).frame(width: 300)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Create") {
                    let items = ([item].compactMap { $0 } + additionalItems)
                    let id = store.create(name: name, items: items)
                    guard !id.isEmpty else { saveError = store.persistenceError; return }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .alert("Couldn’t create collection", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK", role: .cancel) { saveError = nil }
        } message: { Text(saveError ?? "") }
    }
}

/// Sheet to rename an existing collection.
struct RenameCollectionSheet: View {
    let collection: Collection
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var saveError: String?
    @Environment(CollectionStore.self) private var store

    init(collection: Collection) {
        self.collection = collection
        _name = State(initialValue: collection.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Rename Collection").font(.headline)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).frame(width: 300)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") {
                    do { try store.rename(collection.id, to: name); dismiss() }
                    catch { saveError = error.localizedDescription }
                }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .alert("Couldn’t save collection", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK", role: .cancel) { saveError = nil }
        } message: { Text(saveError ?? "") }
    }
}
