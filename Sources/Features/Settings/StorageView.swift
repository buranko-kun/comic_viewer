import SwiftUI
import AppKit

/// Disk utility uses native scrolling and reusable outline rows for large libraries.
struct StorageView: View {
    @Environment(LibraryModel.self) private var library
    @State private var utility = StorageUtility.shared
    @State private var sort: StorageSort = .size
    @State private var pendingDelete: StorageComic?
    private enum StorageSort: String, CaseIterable, Identifiable {
        case size, title, series
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }
    var body: some View {
        var rows: [NativeSettingsRow] = [
            .note("storage-help", "Disk usage for the comics currently in your local library."),
            .choice("storage-sort", "Sort", $sort, StorageSort.allCases.map { ($0.rawValue, $0.label) }),
            .button("storage-rescan", "Rescan") { utility.scan(library: library) }.disabled(utility.isScanning)
        ]
        if let error = utility.errorMessage { rows.append(.note("storage-error", error).asError()) }
        if utility.isScanning { rows.append(.progress("storage-scanning", "Scanning library…")) }
        else if let report = utility.report {
            rows += [.value("storage-total", "Library", bytes(report.totalBytes)), .value("storage-count", "Comics", String(report.comics.count))]
            if let free = report.freeBytes { rows.append(.value("storage-free", "Free", bytes(free))) }
            if let total = report.totalDiskBytes { rows.append(.value("storage-disk", "Disk", bytes(total))) }
            if report.freeBytes != nil { rows.append(.note("storage-volume", "Free space is reported for the first configured library volume.")) }
            let groups = grouped(report.comics).map { group in
                NativeStorageGroup(id: group.id, title: group.series, detail: "\(bytes(group.bytes)) · \(group.comics.count) comics",
                    items: group.comics.map { NativeStorageItem(id: $0.id, title: $0.title, path: $0.url.path, size: $0.displaySize) })
            }
            if groups.isEmpty { rows.append(.note("storage-empty", "No local comics. Add a local library folder and scan again.")) }
            else {
                let byID = Dictionary(uniqueKeysWithValues: report.comics.map { ($0.id, $0) })
                rows.append(.custom("storage-outline", height: 360, make: { NativeStorageOutline() }, update: { view in
                    (view as? NativeStorageOutline)?.update(groups: groups,
                        reveal: { id in if let item = byID[id] { NSWorkspace.shared.activateFileViewerSelecting([item.url]) } },
                        delete: { id in pendingDelete = byID[id] })
                }))
            }
        } else { rows.append(.note("storage-not-scanned", "Scan your library to calculate the disk usage of each comic.")) }
        return NativeSettingsForm(title: "Library Storage", rows: rows)
            .task { if utility.report == nil { utility.scan(library: library) } }
            .alert(item: $pendingDelete) { item in
                Alert(title: Text("Move “\(item.title)” to the Trash?"),
                      message: Text("\(item.displaySize) will be removed from the library and moved to the Trash. Reading state will also be removed."),
                      primaryButton: .cancel(), secondaryButton: .destructive(Text("Move to Trash")) { _ = utility.delete(item, library: library) })
            }
    }
    private func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }
    private struct SeriesGroup: Identifiable {
        let series: String
        let comics: [StorageComic]
        let bytes: Int64

        var id: String { series }
    }

    private func grouped(_ comics: [StorageComic]) -> [SeriesGroup] {
        let buckets = Dictionary(grouping: comics, by: { $0.series })

        return buckets.map { series, values in
            let sorted: [StorageComic]
            switch sort {
            case .size:
                sorted = values.sorted {
                    if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
                    return $0.title.localizedStandardCompare($1.title) == .orderedAscending
                }
            case .title:
                sorted = values.sorted {
                    $0.title.localizedStandardCompare($1.title) == .orderedAscending
                }
            case .series:
                sorted = values.sorted {
                    $0.title.localizedStandardCompare($1.title) == .orderedAscending
                }
            }

            return SeriesGroup(
                series: series,
                comics: sorted,
                bytes: values.reduce(Int64(0)) { $0 + $1.bytes }
            )
        }
        .sorted {
            switch sort {
            case .size:
                if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
                return $0.series.localizedStandardCompare($1.series) == .orderedAscending
            case .title, .series:
                return $0.series.localizedStandardCompare($1.series) == .orderedAscending
            }
        }
    }
}

struct NativeStorageItem: Hashable {
    let id: String
    let title: String
    let path: String
    let size: String
}
struct NativeStorageGroup: Hashable {
    let id: String
    let title: String
    let detail: String
    let items: [NativeStorageItem]
}

/// AppKit only instantiates cells for the visible storage rows.
final class NativeStorageOutline: NSScrollView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private let outline = NSOutlineView()
    private var groups: [NativeStorageGroup] = []
    private var roots: [Node] = []
    private var reveal: (String) -> Void = { _ in }
    private var delete: (String) -> Void = { _ in }
    private final class Node: NSObject {
        let id: String
        let title: String
        let detail: String
        let size: String
        let children: [Node]?
        init(group: NativeStorageGroup) {
            id = group.id; title = group.title; detail = group.detail; size = ""
            children = group.items.map(Node.init)
        }
        init(item: NativeStorageItem) {
            id = item.id; title = item.title; detail = item.path; size = item.size; children = nil
        }
    }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        drawsBackground = false; hasVerticalScroller = true; scrollerStyle = .overlay
        clipsToBounds = true; contentView.clipsToBounds = true
        outline.dataSource = self; outline.delegate = self; outline.backgroundColor = .clear
        outline.rowHeight = 48; outline.indentationPerLevel = 14
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        let title = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title")); title.title = "Comic"; title.width = 440; title.minWidth = 180
        let size = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("size")); size.title = "Size"; size.width = 100; size.minWidth = 90; size.maxWidth = 120
        let actions = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("actions")); actions.title = ""; actions.width = 80; actions.minWidth = 80; actions.maxWidth = 80
        outline.addTableColumn(title); outline.addTableColumn(size); outline.addTableColumn(actions)
        outline.outlineTableColumn = title
        outline.setAccessibilityLabel("Library storage by series")
        documentView = outline
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func update(groups: [NativeStorageGroup], reveal: @escaping (String) -> Void, delete: @escaping (String) -> Void) {
        self.reveal = reveal; self.delete = delete
        guard self.groups != groups else { return }
        let expanded = Set(roots.filter { outline.isItemExpanded($0) }.map(\.id))
        let offset = self.groups.isEmpty ? NSPoint.zero : contentView.bounds.origin
        self.groups = groups; roots = groups.map(Node.init)
        outline.reloadData()
        tile()
        for root in roots where expanded.contains(root.id) { outline.expandItem(root) }
        contentView.scroll(to: offset); reflectScrolledClipView(contentView)
    }
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { (item as? Node)?.children?.count ?? (item == nil ? roots.count : 0) }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { (item as? Node)?.children?[index] ?? roots[index] }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? Node)?.children != nil }
    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat { (item as? Node)?.children == nil ? 48 : 42 }
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? Node, let column = tableColumn?.identifier.rawValue else { return nil }
        if column == "actions" {
            if node.children != nil { return NSView() }
            let id = NSUserInterfaceItemIdentifier("storage-actions")
            let cell = outlineView.makeView(withIdentifier: id, owner: self) as? ActionsCell ?? ActionsCell()
            cell.identifier = id
            cell.show.handler = { [weak self] in self?.reveal(node.id) }
            cell.remove.handler = { [weak self] in self?.delete(node.id) }
            return cell
        }
        let id = NSUserInterfaceItemIdentifier("storage-" + column)
        let cell = outlineView.makeView(withIdentifier: id, owner: self) as? TextCell ?? TextCell()
        cell.identifier = id
        if column == "title" {
            cell.main.stringValue = node.title; cell.sub.stringValue = node.detail
            cell.main.font = .systemFont(ofSize: 13, weight: node.children == nil ? .regular : .semibold)
            cell.sub.isHidden = false
        } else {
            cell.main.stringValue = node.size; cell.sub.stringValue = ""
            cell.main.font = .monospacedSystemFont(ofSize: 12, weight: .regular); cell.main.alignment = .right
            cell.sub.isHidden = true
        }
        return cell
    }
    private final class TextCell: NSTableCellView {
        let main = NSTextField(labelWithString: "")
        let sub = NSTextField(labelWithString: "")
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            main.lineBreakMode = .byTruncatingTail; sub.lineBreakMode = .byTruncatingMiddle
            sub.font = .systemFont(ofSize: 10); sub.textColor = .secondaryLabelColor
            addSubview(main); addSubview(sub); textField = main
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func layout() {
            super.layout()
            main.frame = NSRect(x: 4, y: bounds.height - 22, width: max(0, bounds.width - 8), height: 18)
            sub.frame = NSRect(x: 4, y: 2, width: max(0, bounds.width - 8), height: 14)
        }
    }
    private final class ActionButton: NSButton {
        var handler: (() -> Void)?
        @objc func run() { handler?() }
        init(symbol: String, title: String) {
            super.init(frame: .zero)
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            isBordered = false; toolTip = title; setAccessibilityLabel(title)
            target = self; action = #selector(run)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    }
    private final class ActionsCell: NSTableCellView {
        let show = ActionButton(symbol: "arrow.up.forward.app", title: "Reveal in Finder")
        let remove = ActionButton(symbol: "trash", title: "Move to Trash")
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            remove.contentTintColor = .systemRed
            addSubview(show); addSubview(remove)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func layout() {
            super.layout()
            show.frame = NSRect(x: 4, y: (bounds.height - 24) / 2, width: 26, height: 24)
            remove.frame = NSRect(x: 40, y: (bounds.height - 24) / 2, width: 26, height: 24)
        }
    }
}
