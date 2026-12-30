import SwiftUI
import AppKit

struct ContinuousReaderPageMetrics {
    private(set) var starts: [CGFloat]
    private(set) var heights: [CGFloat]
    private let width: CGFloat

    init(aspects: [CGFloat], width: CGFloat) {
        self.width = width
        heights = aspects.map { width / max(0.01, $0) }
        var offset: CGFloat = 0
        starts = heights.map { height in
            defer { offset += height }
            return offset
        }
    }

    var totalHeight: CGFloat { starts.last.map { $0 + (heights.last ?? 0) } ?? 0 }

    /// Keep the prefix before the first changed aspect. Scroll-only updates do no array work.
    mutating func refresh(aspects: [CGFloat], width: CGFloat, firstChange: Int?) {
        guard self.width == width, starts.count == aspects.count else {
            self = Self(aspects: aspects, width: width)
            return
        }
        guard let firstChange, starts.indices.contains(firstChange) else { return }
        var offset = starts[firstChange]
        for index in firstChange..<starts.count {
            starts[index] = offset
            let height = width / max(0.01, aspects[index])
            heights[index] = height
            offset += height
        }
    }

    func page(at y: CGFloat) -> Int {
        guard !starts.isEmpty else { return 0 }
        var low = 0, high = starts.count
        while low + 1 < high {
            let middle = (low + high) / 2
            if starts[middle] <= y { low = middle } else { high = middle }
        }
        return low
    }

    func visiblePages(from minY: CGFloat, through maxY: CGFloat, overscan: Int = 1) -> ClosedRange<Int>? {
        guard !starts.isEmpty else { return nil }
        let first = max(0, page(at: minY) - overscan)
        let last = min(starts.count - 1, page(at: maxY) + overscan)
        return first...last
    }

    func scrollOffset(anchorPage: Int, fraction: CGFloat, pendingPage: Int?, maximum: CGFloat) -> CGFloat {
        let destination: CGFloat
        if let pendingPage, starts.indices.contains(pendingPage) {
            destination = starts[pendingPage]
        } else if starts.indices.contains(anchorPage) {
            destination = starts[anchorPage] + heights[anchorPage] * fraction
        } else { destination = 0 }
        return min(max(0, destination), max(0, maximum))
    }
}

/// A virtualized strip of upright pages. Scroll position and keyboard/chapter jumps share the
/// existing reader index, so switching layouts and leaving the reader retain the same progress.
/// Native scrolling keeps large page surfaces composited and retains only nearby image views.
struct NativeContinuousComicReader: NSViewRepresentable {
    let model: AppModel
    let makeContextMenu: () -> NSMenu
    func makeCoordinator() -> Coordinator { Coordinator(model: model, makeContextMenu: makeContextMenu) }
    func makeNSView(context: Context) -> ContinuousReaderScrollView {
        let scroll = ContinuousReaderScrollView()
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = true
        scroll.backgroundColor = .black
        scroll.automaticallyAdjustsContentInsets = false
        let document = ContinuousReaderDocument()
        document.wantsLayer = true
        document.layer?.backgroundColor = NSColor.black.cgColor
        scroll.documentView = document
        scroll.contentView.postsBoundsChangedNotifications = true
        context.coordinator.scroll = scroll
        scroll.didLayout = { [weak coordinator = context.coordinator] in coordinator?.layoutPages() }
        context.coordinator.observer = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main
        ) { [weak coordinator = context.coordinator] _ in
            MainActor.assumeIsolated { coordinator?.scrolled() }
        }
        scroll.makeContextMenu = makeContextMenu
        document.makeContextMenu = makeContextMenu
        scroll.setAccessibilityLabel("Continuous comic reader")
        return scroll
    }
    func updateNSView(_ scroll: ContinuousReaderScrollView, context: Context) {
        context.coordinator.makeContextMenu = makeContextMenu
        scroll.makeContextMenu = makeContextMenu
        (scroll.documentView as? ContinuousReaderDocument)?.makeContextMenu = makeContextMenu
        context.coordinator.synchronize()
    }
    static func dismantleNSView(_ scroll: ContinuousReaderScrollView, coordinator: Coordinator) {
        coordinator.detach()
        scroll.didLayout = nil
        scroll.makeContextMenu = nil
        (scroll.documentView as? ContinuousReaderDocument)?.makeContextMenu = nil
    }

    @MainActor final class Coordinator {
        let model: AppModel
        var makeContextMenu: () -> NSMenu
        weak var scroll: ContinuousReaderScrollView?
        var observer: NSObjectProtocol?
        var tasks: [Int: Task<Void, Never>] = [:]
        private var hosts: [Int: ContinuousReaderPageHost] = [:]
        private var aspects: [CGFloat] = []
        private var firstChangedAspect: Int?
        private(set) var createdHostCount = 0
        private var hostedRange: ClosedRange<Int>?
        private var metrics = ContinuousReaderPageMetrics(aspects: [], width: 0)
        private var contentWidth: CGFloat = 0
        private var viewportWidth: CGFloat = 0
        private var pendingJump: Int?
        private var visiblePage: Int
        private var updating = false

        init(model: AppModel, makeContextMenu: @escaping () -> NSMenu) {
            self.model = model
            self.makeContextMenu = makeContextMenu
            visiblePage = model.index
            pendingJump = model.index
        }
        func detach() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            scroll = nil
            for task in tasks.values { task.cancel() }
            tasks.removeAll()
            for host in hosts.values { host.recycle() }
            hosts.removeAll()
            hostedRange = nil
        }

        func synchronize() {
            if aspects.count != model.items.count {
                aspects = Array(aspects.prefix(model.items.count))
                aspects += Array(repeating: 2.0 / 3.0, count: model.items.count - aspects.count)
            }
            if model.index != visiblePage { pendingJump = model.index; visiblePage = model.index }
            layoutPages()
        }
        private func page(at y: CGFloat) -> Int {
            metrics.page(at: y)
        }
        func layoutPages() {
            guard !updating, let scroll, let document = scroll.documentView,
                  scroll.contentSize.width > 0, !aspects.isEmpty else { return }
            updating = true
            defer { updating = false }
            let offset = scroll.contentView.bounds.minY
            let anchor = page(at: offset)
            let fraction = metrics.heights.indices.contains(anchor)
                ? max(0, (offset - metrics.starts[anchor]) / metrics.heights[anchor]) : 0
            viewportWidth = scroll.contentSize.width
            contentWidth = min(1000, viewportWidth)
            metrics.refresh(aspects: aspects, width: contentWidth, firstChange: firstChangedAspect)
            firstChangedAspect = nil
            document.setFrameSize(NSSize(width: viewportWidth, height: max(metrics.totalHeight, scroll.contentSize.height)))
            let requestedJump = pendingJump
            if let requestedJump, metrics.starts.indices.contains(requestedJump) {
                self.pendingJump = nil
            }
            let limit = max(0, document.frame.height - scroll.contentSize.height)
            let destination = metrics.scrollOffset(anchorPage: anchor, fraction: fraction,
                                                   pendingPage: requestedJump, maximum: limit)
            scroll.contentView.scroll(to: CGPoint(x: 0, y: destination))
            scroll.reflectScrolledClipView(scroll.contentView)
            updateHosts(reposition: true)
        }
        func scrolled() {
            guard !updating, let scroll, !metrics.starts.isEmpty else { return }
            let line = scroll.contentView.bounds.minY + min(100, scroll.contentSize.height * 0.15)
            let current = page(at: line)
            visiblePage = current
            if model.index != current { model.goTo(index: current) }
            updateHosts()
        }
        private func updateHosts(reposition: Bool = false) {
            guard let scroll, let document = scroll.documentView, !metrics.starts.isEmpty else { return }
            let bounds = scroll.contentView.bounds
            guard let visiblePages = metrics.visiblePages(from: bounds.minY, through: bounds.maxY) else { return }
            guard reposition || hostedRange != visiblePages else { return }
            hostedRange = visiblePages
            // Transfer outgoing views directly to incoming pages in the same layout pass.
            // No offscreen pool survives a resize, jump or reader teardown.
            var outgoing: [ContinuousReaderPageHost] = []
            for index in Array(hosts.keys) where !visiblePages.contains(index) {
                tasks.removeValue(forKey: index)?.cancel()
                if let host = hosts.removeValue(forKey: index) { outgoing.append(host) }
            }
            defer { for host in outgoing { host.recycle() } }
            for index in visiblePages {
                let host: ContinuousReaderPageHost
                if let existing = hosts[index] { host = existing }
                else {
                    if let recycled = outgoing.popLast() {
                        host = recycled
                        host.prepare(page: index)
                    } else {
                        host = ContinuousReaderPageHost(page: index)
                        createdHostCount += 1
                        host.image.makeContextMenu = { [weak self] in self?.makeContextMenu() }
                        document.addSubview(host)
                    }
                    host.retry = { [weak self] in self?.load(index) }
                    hosts[index] = host
                    load(index)
                }
                host.frame = CGRect(x: (viewportWidth - contentWidth) / 2,
                    y: metrics.starts[index], width: contentWidth, height: metrics.heights[index])
            }
        }
        private func load(_ index: Int) {
            guard tasks[index] == nil, let host = hosts[index] else { return }
            // Present a resident page before AppKit draws the recycled host. Apply
            // aspect changes after this layout pass to avoid re-entering updateHosts.
            let resident = model.residentContinuousPage(at: index)
            if let resident {
                host.show(resident.cgImage)
                if aspects[index] == resident.pixelSize.width / resident.pixelSize.height { return }
            } else { host.showLoading() }
            let ticket = UUID()
            host.previewTicket = ticket
            let pixels = min(4096, Int(max(1, contentWidth) * (scroll?.window?.backingScaleFactor ?? 2) * 2))
            tasks[index] = Task { @MainActor [weak self, model] in
                guard !Task.isCancelled else { return }
                let gate = PreviewGate(start: ReaderPerformance.now())
                let image: DisplayImage?
                if let resident { image = resident }
                else {
                    image = await model.continuousPage(at: index, maxPixel: pixels) { [weak self, weak host] preview in
                        gate.offer { [weak self, weak host] in
                            guard let host, host.previewTicket == ticket, self?.hosts[index] === host else { return false }
                            host.show(preview.cgImage)
                            return true
                        }
                    }
                }
                gate.finish()
                guard !Task.isCancelled, let self, let host = self.hosts[index] else { return }
                tasks[index] = nil
                host.previewTicket = nil
                if let image {
                    if resident == nil { host.show(image.cgImage) }
                    let aspect = CGFloat(image.cgImage.width) / CGFloat(image.cgImage.height)
                    if aspects[index] != aspect {
                        aspects[index] = aspect
                        firstChangedAspect = min(firstChangedAspect ?? index, index)
                        layoutPages()
                    }
                } else { host.showFailure() }
            }
        }
    }
}

final class ContinuousReaderDocument: NSView {
    var makeContextMenu: (() -> NSMenu)?
    override func menu(for event: NSEvent) -> NSMenu? { makeContextMenu?() }
    override var isFlipped: Bool { true }
}
final class ContinuousReaderScrollView: NSScrollView {
    var makeContextMenu: (() -> NSMenu)?
    override func menu(for event: NSEvent) -> NSMenu? { makeContextMenu?() }
    var didLayout: (() -> Void)?
    override func layout() { super.layout(); didLayout?() }
}
final class ContinuousReaderPageHost: NSView {
    var previewTicket: UUID?
    let image = ContinuousReaderImageView()
    let label = NSTextField(labelWithString: "")
    let retryButton = NSButton(title: "Retry page", target: nil, action: nil)
    var retry: (() -> Void)?
    init(page: Int) {
        super.init(frame: .zero)
        image.imageScaling = .scaleProportionallyUpOrDown
        prepare(page: page)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        retryButton.target = self; retryButton.action = #selector(retryClicked)
        retryButton.isHidden = true
        addSubview(image); addSubview(label); addSubview(retryButton)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layout() {
        super.layout()
        image.frame = bounds
        label.frame = CGRect(x: 0, y: bounds.midY, width: bounds.width, height: 24)
        retryButton.frame = CGRect(x: bounds.midX - 50, y: bounds.midY - 34, width: 100, height: 28)
    }
    func prepare(page: Int) {
        previewTicket = nil
        image.image = nil
        image.setAccessibilityLabel("Page \(page + 1)")
        label.stringValue = "Loading page \(page + 1)…"
        retry = nil
        showLoading()
    }
    func recycle() {
        previewTicket = nil
        image.image = nil
        removeFromSuperview()
    }
    func showLoading() { label.isHidden = false; retryButton.isHidden = true }
    func show(_ cg: CGImage) {
        let page = NSImage(cgImage: cg, size: CGSize(width: cg.width, height: cg.height))
        page.cacheMode = .never
        image.image = page
        label.isHidden = true; retryButton.isHidden = true
    }
    func showFailure() { label.stringValue = "This page couldn't load"; label.isHidden = false; retryButton.isHidden = false }
    @objc private func retryClicked() { retry?() }
}


/// Shared native image host used by the continuous reader's recycled page views.
final class ContinuousReaderImageView: NSImageView {
    var makeContextMenu: (() -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? { makeContextMenu?() }
}
