import SwiftUI
import AppKit

/// Stores vertical offsets for screens that are temporarily removed during navigation. SwiftUI
/// recreates the library and collection views when the reader opens, so their local scroll state
/// alone cannot restore the user's place when Escape returns to them.
@MainActor
enum VerticalScrollPositionMemory {
    static var offsets: [String: CGFloat] = (UserDefaults.standard.dictionary(forKey: "navigation.scrollOffsets") as? [String: Double] ?? [:]).mapValues { CGFloat($0) }
    private static var persistedOffsets = offsets
    static func hasPosition(for key: String) -> Bool { offsets[key] != nil }
    static func relocate(from source: String, to destination: String) {
        offsets = Dictionary(offsets.map { (LibraryModel.relocatedViewKey($0.key, from: source, to: destination), $0.value) }, uniquingKeysWith: { first, _ in first })
        persist()
    }
    static func persist() {
        guard offsets != persistedOffsets else { return }
        UserDefaults.standard.set(offsets.mapValues { Double($0) }, forKey: "navigation.scrollOffsets")
        persistedOffsets = offsets
    }
}

private struct VerticalScrollPositionProbe: NSViewRepresentable {
    let key: String

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.configure(key: key)
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.configure(key: key)
    }

    static func dismantleNSView(_ view: ProbeView, coordinator: ()) {
        view.detachAndSave()
    }

    final class ProbeView: NSView {
        private var key = ""
        private weak var scrollView: NSScrollView?
        private weak var clipView: NSClipView?
        private var didRestore = false
        private var restoring = false
        private var pendingOffset: CGFloat?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.attachIfNeeded() }
        }

        override func layout() {
            super.layout()
            attachIfNeeded()
        }

        func configure(key newKey: String) {
            guard key != newKey else { attachIfNeeded(); return }
            detachAndSave()
            key = newKey
            didRestore = false
            DispatchQueue.main.async { [weak self] in self?.attachIfNeeded() }
        }

        func detachAndSave() {
            saveOffset()
            VerticalScrollPositionMemory.persist()
            if let clipView {
                NotificationCenter.default.removeObserver(
                    self,
                    name: NSView.boundsDidChangeNotification,
                    object: clipView
                )
            }
            clipView = nil
            scrollView = nil
        }

        private func attachIfNeeded() {
            guard !key.isEmpty else { return }
            if let window, let scrollView, scrollView.window === window, clipView === scrollView.contentView { return }
            var ancestor = superview
            while let view = ancestor, !(view is NSScrollView) { ancestor = view.superview }
            let found = (ancestor as? NSScrollView) ?? matchingScrollViewInWindow()
            guard let found else { return }
            let clip = found.contentView
            guard scrollView !== found || clipView !== clip else { return }

            detachAndSave()
            scrollView = found
            clipView = clip
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(clipBoundsChanged),
                name: NSView.boundsDidChangeNotification,
                object: clip
            )

            guard !didRestore else { return }
            didRestore = true
            pendingOffset = VerticalScrollPositionMemory.offsets[key]
            restoring = true
            let restoreKey = key
            for delay in [0.05, 0.25, 0.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard self?.key == restoreKey else { return }
                    self?.restoreOffsetIfNeeded()
                    if delay == 0.5 { self?.restoring = false }
                }
            }
        }

        /// SwiftUI may host a representable overlay beside (rather than inside) the native
        /// NSScrollView. In that case, find the scroll view occupying the same window region.
        private func matchingScrollViewInWindow() -> NSScrollView? {
            guard let window, bounds.width > 0, bounds.height > 0 else { return nil }
            let probeRect = convert(bounds, to: nil)
            var candidates: [NSScrollView] = []
            func collect(_ view: NSView) {
                if let scroll = view as? NSScrollView { candidates.append(scroll) }
                for child in view.subviews { collect(child) }
            }
            if let content = window.contentView { collect(content) }

            let probeArea = max(1, probeRect.width * probeRect.height)
            return candidates
                .map { scroll -> (NSScrollView, CGFloat) in
                    let rect = scroll.convert(scroll.bounds, to: nil)
                    let intersection = rect.intersection(probeRect)
                    let area = intersection.isNull ? 0 : intersection.width * intersection.height
                    let coverage = area / probeArea
                    let viewportArea = rect.width * rect.height
                    return (scroll, coverage + min(viewportArea / probeArea, 1) * 0.001)
                }
                .filter { $0.1 > 0.5 }
                .max { $0.1 < $1.1 }?.0
        }

        @objc private func clipBoundsChanged() { saveOffset() }

        private func saveOffset() {
            guard !restoring, !key.isEmpty, let clipView else { return }
            VerticalScrollPositionMemory.offsets[key] = clipView.bounds.origin.y
        }

        private func restoreOffsetIfNeeded() {
            guard let scrollView, let clipView,
                  let saved = pendingOffset, saved > 0 else { return }
            let documentHeight = scrollView.documentView?.bounds.height ?? 0
            let viewportHeight = clipView.bounds.height
            guard documentHeight > viewportHeight else { return }
            let maximum = max(0, documentHeight - viewportHeight)
            clipView.scroll(to: CGPoint(x: clipView.bounds.origin.x, y: min(saved, maximum)))
            scrollView.reflectScrolledClipView(clipView)
        }
    }
}

extension View {
    /// Preserve this vertical scroll view's offset while its screen is offstage.
    func preservingVerticalScrollPosition(_ key: String) -> some View {
        overlay {
            VerticalScrollPositionProbe(key: key)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
        }
    }
}
