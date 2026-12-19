import SwiftUI
import AppKit

/// Native item recycling for cover-heavy grids and shelves. Only visible cells host SwiftUI;
/// reusing a cell discards its old root so thumbnail tasks and view-held images are released.
struct RecyclingCoverGrid: NSViewRepresentable {
    let ids: [String]
    let revision: String
    var horizontal = false
    var topInset: CGFloat = 60
    var tileWidth: CGFloat = GridStyle.tileTarget
    var scrollToIndex: Int? = nil
    let card: (Int) -> AnyView

    // Each AppKit cell creates a new SwiftUI tree. Forward the surrounding stores
    // explicitly, including for reused cells. Standalone grids may have no stores.
    @Environment(CollectionStore.self) private var collections: CollectionStore?
    @Environment(DownloadManager.self) private var downloads: DownloadManager?
    @Environment(LibraryModel.self) private var library: LibraryModel?
    @Environment(AppRouter.self) private var router: AppRouter?

    private func hostedCard(_ index: Int) -> AnyView {
        AnyView(card(index).environment(collections).environment(downloads)
            .environment(library).environment(router))
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = CoverScrollView()
        scroll.horizontalOnly = horizontal
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = !horizontal
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        let collection = NSCollectionView()
        collection.backgroundColors = [.clear]
        collection.isSelectable = false
        if horizontal {
            let layout = NSCollectionViewFlowLayout()
            layout.scrollDirection = .horizontal
            layout.itemSize = NSSize(width: tileWidth, height: CoverRecyclingLayout.cardHeight)
            layout.minimumLineSpacing = GridStyle.spacing
            layout.minimumInteritemSpacing = GridStyle.rowSpacing
            layout.sectionInset = NSEdgeInsets(top: 0, left: GridStyle.hPadding, bottom: 0, right: GridStyle.hPadding)
            collection.collectionViewLayout = layout
        } else {
            let layout = CoverRecyclingLayout()
            layout.topInset = topInset
            collection.collectionViewLayout = layout
        }
        // Setting the layout creates the modern AppKit collection core; register after it.
        collection.register(Cell.self, forItemWithIdentifier: Cell.identifier)
        collection.dataSource = context.coordinator
        collection.delegate = context.coordinator
        collection.frame = scroll.contentView.bounds
        collection.autoresizingMask = [.width]
        scroll.documentView = collection
        context.coordinator.collection = collection
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        let changedIDs = coordinator.parent.ids != ids
        let changedContent = coordinator.parent.revision != revision
        let resized = coordinator.parent.tileWidth != tileWidth
        let focusMoved = coordinator.parent.scrollToIndex != scrollToIndex
        coordinator.parent = self
        guard let collection = coordinator.collection else { return }
        if !coordinator.loaded || changedIDs || resized {
            coordinator.loaded = true
            if horizontal, let layout = collection.collectionViewLayout as? NSCollectionViewFlowLayout {
                layout.itemSize = NSSize(width: tileWidth, height: CoverRecyclingLayout.cardHeight)
            }
            collection.reloadData()
            collection.collectionViewLayout?.invalidateLayout()
            scroll.needsLayout = true
        } else if changedContent {
            for item in collection.visibleItems() {
                guard let path = collection.indexPath(for: item), ids.indices.contains(path.item) else { continue }
                (item as? Cell)?.configure(hostedCard(path.item), identity: ids[path.item], revision: revision)
            }
        }
        if focusMoved, let index = scrollToIndex, ids.indices.contains(index) {
            collection.scrollToItems(at: [IndexPath(item: index, section: 0)], scrollPosition: .centeredVertically)
        }
    }
    final class CoverScrollView: NSScrollView {
        var horizontalOnly = false
        override func scrollWheel(with event: NSEvent) {
            if horizontalOnly && abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) && !event.modifierFlags.contains(.shift) {
                nextResponder?.scrollWheel(with: event)
            } else { super.scrollWheel(with: event) }
        }
    }
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
        var parent: RecyclingCoverGrid
        weak var collection: NSCollectionView?
        var loaded = false
        init(parent: RecyclingCoverGrid) { self.parent = parent }
        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { parent.ids.count }
        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let item = collectionView.makeItem(withIdentifier: Cell.identifier, for: indexPath) as! Cell
            if parent.ids.indices.contains(indexPath.item) {
                item.configure(parent.hostedCard(indexPath.item), identity: parent.ids[indexPath.item], revision: parent.revision)
            }
            return item
        }
        func collectionView(_ collectionView: NSCollectionView, willDisplay item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) {
            guard let cell = item as? Cell, parent.ids.indices.contains(indexPath.item),
                  cell.identity != parent.ids[indexPath.item] || cell.revision != parent.revision else { return }
            cell.configure(parent.hostedCard(indexPath.item), identity: parent.ids[indexPath.item], revision: parent.revision)
        }
    }
    typealias Cell = RecyclingCoverCell

}

@objc(ComicViewerRecyclingCoverCell)
final class RecyclingCoverCell: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("RecyclingCoverCell")
    private(set) static var hostingViewsCreated = 0
    private(set) static var configurations = 0
    private var host: NSHostingView<AnyView>?
    private(set) var identity = ""
    private(set) var revision = ""
    override func loadView() { view = NSView() }
    func configure(_ content: AnyView, identity: String, revision: String) {
        self.identity = identity
        self.revision = revision
        Self.configurations += 1
        let root = AnyView(content.id(identity).frame(width: GridStyle.tileTarget, height: CoverRecyclingLayout.cardHeight, alignment: .topLeading))
        if let host { host.rootView = root }
        else {
            Self.hostingViewsCreated += 1
            let hosting = NSHostingView(rootView: root)
            hosting.sizingOptions = []
            hosting.frame = view.bounds
            hosting.autoresizingMask = [.width, .height]
            view.addSubview(hosting)
            host = hosting
        }
    }
    override func prepareForReuse() {
        super.prepareForReuse()
        host?.rootView = AnyView(EmptyView())
        identity = ""
        revision = ""
    }
}

/// Constant-time geometry and attributes only for the visible rows, even for very large libraries.
final class CoverRecyclingLayout: NSCollectionViewLayout {
    static var cardHeight: CGFloat { GridStyle.tileTarget * 1.5 + 40 }
    var horizontal = false
    var topInset: CGFloat = 60
    private var width: CGFloat = 0
    private var columns = 1
    private var count = 0
    override func prepare() {
        super.prepare()
        width = collectionView?.enclosingScrollView?.contentView.bounds.width ?? collectionView?.bounds.width ?? 0
        count = collectionView?.numberOfItems(inSection: 0) ?? 0
        columns = max(1, Int((width - GridStyle.hPadding * 2 + GridStyle.spacing) / (GridStyle.tileTarget + GridStyle.spacing)))
    }
    override var collectionViewContentSize: NSSize {
        if horizontal {
            return NSSize(width: max(width, GridStyle.hPadding * 2 + CGFloat(count) * (GridStyle.tileTarget + GridStyle.spacing) - GridStyle.spacing), height: Self.cardHeight)
        }
        let rows = Int(ceil(Double(count) / Double(columns)))
        return NSSize(width: width, height: topInset + CGFloat(rows) * (Self.cardHeight + GridStyle.rowSpacing) + 24)
    }
    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        (collectionView?.enclosingScrollView?.contentView.bounds.width ?? newBounds.width) != width
    }
    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard indexPath.item < count else { return nil }
        let item = indexPath.item
        let column = horizontal ? item : item % columns
        let row = horizontal ? 0 : item / columns
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: indexPath)
        attributes.frame = NSRect(x: GridStyle.hPadding + CGFloat(column) * (GridStyle.tileTarget + GridStyle.spacing),
            y: topInset + CGFloat(row) * (Self.cardHeight + GridStyle.rowSpacing), width: GridStyle.tileTarget, height: Self.cardHeight)
        return attributes
    }
    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        guard count > 0 else { return [] }
        let step = horizontal ? GridStyle.tileTarget + GridStyle.spacing : Self.cardHeight + GridStyle.rowSpacing
        let origin = horizontal ? GridStyle.hPadding : topInset
        let first = max(0, Int(floor(((horizontal ? rect.minX : rect.minY) - origin) / step)))
        let last = max(first, Int(ceil(((horizontal ? rect.maxX : rect.maxY) - origin) / step)))
        let lower = min(count, first * (horizontal ? 1 : columns))
        let upper = min(count, (last + 1) * (horizontal ? 1 : columns))
        return (lower..<upper).compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) }
    }
}
