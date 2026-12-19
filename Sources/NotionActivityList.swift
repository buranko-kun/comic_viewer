import AppKit

private extension NotionSyncActivity.State {
    var label: String {
        switch self {
        case .ready: "Ready to sync"
        case .syncing: "Syncing…"
        case .synced: "Synced"
        case .failed: "Needs retry"
        }
    }
}

/// Reusable native rows keep a long sync history inexpensive to scroll.
final class NativeNotionActivityList: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private var activities: [NotionSyncActivity] = []
    private var onMetadata: ((NotionSyncActivity) -> Void)?
    private let dateFormatter: DateFormatter = {
        let formatter = DateFormatter(); formatter.dateStyle = .short; formatter.timeStyle = .short; return formatter
    }()
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        drawsBackground = false; hasVerticalScroller = true; scrollerStyle = .overlay
        clipsToBounds = true; contentView.clipsToBounds = true
        table.dataSource = self; table.delegate = self; table.backgroundColor = .clear
        table.rowHeight = 60; table.intercellSpacing = NSSize(width: 10, height: 2)
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.usesAlternatingRowBackgroundColors = true
        let comic = NSTableColumn(identifier: .init("comic")); comic.title = "Comic"; comic.width = 430; comic.minWidth = 200
        let state = NSTableColumn(identifier: .init("state")); state.title = "Notion sync"; state.width = 170; state.minWidth = 150; state.maxWidth = 190
        let action = NSTableColumn(identifier: .init("metadata")); action.title = ""; action.width = 105; action.minWidth = 100; action.maxWidth = 110
        table.addTableColumn(comic); table.addTableColumn(state); table.addTableColumn(action)
        table.setAccessibilityLabel("Comics ready for Notion and recent sync results")
        documentView = table
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func update(_ activities: [NotionSyncActivity], onMetadata: ((NotionSyncActivity) -> Void)? = nil) {
        self.onMetadata = onMetadata
        guard self.activities != activities else { return }
        let offset = contentView.bounds.origin
        let selectedID = self.activities.indices.contains(table.selectedRow) ? self.activities[table.selectedRow].id : nil
        self.activities = activities; table.reloadData(); tile()
        if let selectedID, let index = activities.firstIndex(where: { $0.id == selectedID }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        contentView.scroll(to: offset); reflectScrolledClipView(contentView)
    }
    func numberOfRows(in tableView: NSTableView) -> Int { activities.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard activities.indices.contains(row), let identifier = tableColumn?.identifier else { return nil }
        if identifier.rawValue == "metadata" {
            let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? ActionCell ?? ActionCell()
            cell.identifier = identifier
            let activity = activities[row]
            cell.button.handler = { [weak self] in self?.onMetadata?(activity) }
            cell.button.setAccessibilityLabel("Metadata for " + activity.title)
            return cell
        }
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? Cell ?? Cell()
        cell.identifier = identifier
        let activity = activities[row]
        if identifier.rawValue == "comic" {
            cell.title.stringValue = activity.title
            let date = activity.updatedAt.map { dateFormatter.string(from: $0) }
            cell.detail.stringValue = activity.error ?? [activity.readingStatus, activity.metadataStatus, date].compactMap { $0 }.joined(separator: " · ")
            cell.detail.textColor = activity.state == .failed ? .systemOrange : .secondaryLabelColor
            cell.toolTip = activity.error ?? [activity.title, activity.metadataStatus].compactMap { $0 }.joined(separator: "\n")
            cell.symbol.image = nil
        } else {
            cell.title.stringValue = activity.state.label
            cell.detail.stringValue = activity.readingStatus
            cell.detail.textColor = .secondaryLabelColor
            let symbol: String
            let color: NSColor
            switch activity.state {
            case .ready: symbol = "arrow.up.circle"; color = .systemBlue
            case .syncing: symbol = "arrow.triangle.2.circlepath"; color = .secondaryLabelColor
            case .synced: symbol = "checkmark.circle.fill"; color = .systemGreen
            case .failed: symbol = "exclamationmark.triangle.fill"; color = .systemOrange
            }
            cell.symbol.image = NSImage(systemSymbolName: symbol, accessibilityDescription: activity.state.label)
            cell.symbol.contentTintColor = color
            cell.toolTip = activity.error ?? activity.state.label
        }
        cell.needsLayout = true
        return cell
    }
    private final class ActionButton: NSButton {
        var handler: (() -> Void)?
        init() {
            super.init(frame: .zero); title = "Metadata…"; bezelStyle = .rounded
            font = .systemFont(ofSize: 12); target = self; action = #selector(run)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        @objc private func run() { handler?() }
    }
    private final class ActionCell: NSTableCellView {
        let button = ActionButton()
        override init(frame frameRect: NSRect) { super.init(frame: frameRect); addSubview(button) }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func layout() { super.layout(); button.frame = NSRect(x: 2, y: (bounds.height - 28) / 2, width: max(0, bounds.width - 4), height: 28) }
    }
    private final class Cell: NSTableCellView {
        let title = NSTextField(labelWithString: "")
        let detail = NSTextField(labelWithString: "")
        let symbol = NSImageView()
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            title.font = .systemFont(ofSize: 13, weight: .medium); title.lineBreakMode = .byTruncatingTail
            detail.font = .systemFont(ofSize: 11); detail.lineBreakMode = .byTruncatingTail
            addSubview(title); addSubview(detail); addSubview(symbol); textField = title
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func layout() {
            super.layout()
            let inset: CGFloat = symbol.image == nil ? 4 : 28
            symbol.frame = NSRect(x: 4, y: 23, width: 18, height: 18)
            title.frame = NSRect(x: inset, y: 31, width: max(0, bounds.width - inset - 4), height: 18)
            detail.frame = NSRect(x: inset, y: 10, width: max(0, bounds.width - inset - 4), height: 16)
        }
    }
}
