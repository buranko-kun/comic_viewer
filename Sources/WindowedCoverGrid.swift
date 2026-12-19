import SwiftUI
import CoreGraphics
import Observation
import AppKit

// MARK: - A–Z jump rail

/// One entry in the A–Z rail: a letter and the id of the first grid item under it.
struct AZLetter: Hashable {
    let letter: String; let id: String; let index: Int

    /// The rail bucket for a title: its uppercased initial, or "#" for anything non-letter (digits,
    /// symbols). Kept identical for every grid.
    static func bucket(_ title: String) -> String {
        guard let ch = title.trimmingCharacters(in: .whitespaces).uppercased().first else { return "#" }
        return ch.isLetter ? String(ch) : "#"
    }

    /// Build the A–Z index for an **already-sorted** list: the first item under each bucket, in the
    /// list's own order (so "#" lands wherever digit/symbol titles sort — the top, matching every
    /// grid — not force-sorted elsewhere).
    static func index<T>(_ items: [T], id: (T) -> String, title: (T) -> String) -> [AZLetter] {
        var out: [AZLetter] = []
        var seen = Set<String>()
        for (i, item) in items.enumerated() {
            let l = bucket(title(item))
            if seen.insert(l).inserted { out.append(AZLetter(letter: l, id: id(item), index: i)) }
        }
        return out
    }
}

/// The A–Z jump rail shared by every alphabetical grid: current-position letter red, hovered gray,
/// tap jumps. Callers supply the letters, the active letter, and a jump handler.
struct AZLetterRail: View {
    let letters: [AZLetter]
    let activeLetter: String?
    let onJump: (AZLetter) -> Void
    /// Optional "surprise me" control at the very top of the rail (before "#"): `active` highlights
    /// it (random landing showing), `action` toggles the mode. nil = no shuffle control.
    var shuffle: (active: Bool, action: () -> Void)? = nil
    var onReshuffle: (() -> Void)? = nil
    @State private var hovered: String?

    var body: some View {
        VStack(spacing: 0) {
            if let shuffle {
                Button(action: shuffle.action) {
                    Image(systemName: "shuffle")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(shuffle.active ? .red : (hovered == "⇄" ? .gray : .white.opacity(0.55)))
                        .frame(width: 18, height: 17)
                        .background { if hovered == "⇄" { Capsule().fill(.white.opacity(0.18)) } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? "⇄" : (hovered == "⇄" ? nil : hovered) }
                .pointingHandCursor()
                .help(shuffle.active ? "Turn shuffle off" : "Turn shuffle on")
                .accessibilityLabel(shuffle.active ? "Turn shuffle off" : "Turn shuffle on")
                .contextMenu {
                    if let onReshuffle { Button("Shuffle again", action: onReshuffle) }
                }
            }
            ForEach(letters, id: \.letter) { entry in
                Text(entry.letter)
                    .font(.system(size: 10, weight: entry.letter == activeLetter ? .bold : .semibold))
                    .foregroundStyle(color(for: entry.letter))
                    .frame(width: 18, height: 15)
                    .background { if entry.letter == hovered { Capsule().fill(.white.opacity(0.18)) } }
                    .contentShape(Rectangle())
                    .onHover { hovered = $0 ? entry.letter : (hovered == entry.letter ? nil : hovered) }
                    .pointingHandCursor()
                    .onTapGesture { onJump(entry) }
            }
        }
        .padding(.vertical, 6)
        .background(.white.opacity(0.06), in: Capsule())
        .padding(.trailing, 6)
    }

    private func color(for letter: String) -> Color {
        if letter == activeLetter { return .red }
        if letter == hovered { return .gray }
        return .white.opacity(0.55)
    }
}

// MARK: - Windowed A–Z cover grid (shared engine for every catalog browser)

/// The one windowed, A–Z-navigable cover grid behind both catalog browsers. It renders a `pageSize`
/// slice starting at `windowStart`, extends the window as you scroll near the end, tracks the active
/// letter from the scroll offset, and — crucially — **jumps by re-windowing**: tapping a rail letter
/// unloads the rest and reloads the slice at that letter, snapping to the top (no long scroll). This
/// keeps the jump behavior identical across servers. Callers supply the items, the shared letter
/// index, a cell, optional `header` (banners / empty state) and `leading` (folders, shown only at the
/// list head), plus hooks for prefetch/anchoring (`onActiveIndex`) and reset (`onReset`).
struct WindowedCoverGrid<Item: Identifiable, Cell: View, Header: View, Leading: View>: View
where Item.ID == String {
    let items: [Item]
    let letters: [AZLetter]
    @Binding var windowStart: Int
    @Binding var windowCount: Int
    /// When this string changes (search / sort / level), the window resets to the top.
    let resetKey: String
    var target: CGFloat = GridStyle.tileTarget
    var pageSize: Int = 400
    var showRail: Bool = true
    /// Scroll-restore target applied once on first appear (nil = start at top).
    var restoreID: String? = nil
    var onActiveIndex: (Int) -> Void = { _ in }
    var onReset: () -> Void = {}
    /// When set, a shuffle control shows atop the rail; `shuffleActive` highlights it and suppresses
    /// the A–Z "you are here" highlight (a random order has no alphabetical position).
    var shuffleActive: Bool = false
    var onShuffle: (() -> Void)? = nil
    var onReshuffle: (() -> Void)? = nil
    /// Called just before a rail letter jump — lets a shuffling caller flip back to the A–Z list so
    /// the jump index lands correctly.
    var onBeforeLetterJump: () -> Void = {}
    @ViewBuilder var header: () -> Header
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var cell: (Item) -> Cell

    @State private var scrollMinY: CGFloat = 0
    @State private var contentHeight: CGFloat = 0
    @State private var didRestore = false
    private let topID = "wcg-top"
    private let space = "wcgScroll"

    var body: some View {
        GeometryReader { geo in
            let cols = GridStyle.columns(geo.size.width, target: target)
            let total = items.count
            let lo = min(windowStart, max(0, total - 1))
            let hi = min(lo + windowCount, total)
            let slice = items[lo..<hi]
            let triggerID: String? = hi < total ? slice[max(lo, hi - 16)].id : nil
            let frac = contentHeight > geo.size.height
                ? min(1, max(0, -scrollMinY / (contentHeight - geo.size.height))) : 0
            let activeIdx = lo + Int(frac * Double(max(0, slice.count - 1)))
            let activeLetter = shuffleActive ? nil : letters.last { $0.index <= activeIdx }?.letter
            ScrollViewReader { proxy in
                ScrollView {
                    GeometryReader { g in
                        Color.clear.preference(key: GridScrollOffsetKey.self,
                                               value: g.frame(in: .named(space)).minY)
                    }
                    .frame(height: 0).id(topID)
                    header()
                    // The columns are fixed width, so centering the grid shifts the first cover
                    // away from the same left guide used by the toolbar and section headings.
                    LazyVGrid(columns: cols, alignment: .leading, spacing: GridStyle.rowSpacing) {
                        if lo == 0 { leading() }
                        ForEach(slice) { item in
                            cell(item).id(item.id)
                                .onAppear {
                                    if item.id == triggerID {
                                        windowCount = min(windowCount + pageSize, total - lo)
                                    }
                                }
                        }
                    }
                    .padding(.horizontal, GridStyle.hPadding).padding(.top, 20)
                    .background(GeometryReader { g in
                        Color.clear.preference(key: GridContentHeightKey.self, value: g.size.height)
                    })
                    if hi < total {
                        ProgressView().controlSize(.small).padding(.vertical, 20).frame(maxWidth: .infinity)
                    }
                    Color.clear.frame(height: 24)
                }
                .preservingVerticalScrollPosition("catalog:\(resetKey)")
                .coordinateSpace(name: space)
                .onPreferenceChange(GridScrollOffsetKey.self) { scrollMinY = $0 }
                .onPreferenceChange(GridContentHeightKey.self) { contentHeight = $0 }
                .onChange(of: activeIdx) { _, idx in onActiveIndex(idx) }
                .onAppear {
                    guard !didRestore, !VerticalScrollPositionMemory.hasPosition(for: "catalog:\(resetKey)"),
                          let id = restoreID else { return }
                    didRestore = true
                    for delay in [0.05, 0.25] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { proxy.scrollTo(id, anchor: .top) }
                    }
                }
                .overlay(alignment: .trailing) {
                    if showRail && (letters.count > 2 || onShuffle != nil) {
                        AZLetterRail(
                            letters: letters, activeLetter: activeLetter,
                            onJump: { entry in
                                onBeforeLetterJump()
                                windowStart = entry.index
                                windowCount = pageSize
                                DispatchQueue.main.async { proxy.scrollTo(topID, anchor: .top) }
                            },
                            shuffle: onShuffle.map { action in (active: shuffleActive, action: action) },
                            onReshuffle: onReshuffle)
                    }
                }
                .onChange(of: resetKey) { _, _ in
                    windowStart = 0; windowCount = pageSize
                    onReset()
                    proxy.scrollTo(topID, anchor: .top)
                }
            }
        }
    }
}

/// Publishes a scroll view's top offset (negative as you scroll down) for "you are here" tracking.
struct GridScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
/// Publishes a grid's total content height (for the scroll fraction that drives the A–Z highlight).
struct GridContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
