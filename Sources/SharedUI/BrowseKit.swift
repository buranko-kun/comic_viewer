import SwiftUI
import CoreGraphics
import Observation
import AppKit

/// Shared look-and-feel for every cover grid in the app — Library, Online catalogs, and Collections.
/// Centralizing the *visual* layer here keeps all grids
/// pixel-identical and gives one place to tune them. (Behavior-only helpers — `RemoteImageCache`,
/// `ThumbnailCache` and `KeyMonitor` are already shared and used directly.)

/// The single source of truth for grid metrics: card size, spacing, padding, corner radius.
enum GridStyle {
    static var tileTarget: CGFloat {
        let stored = UserDefaults.standard.double(forKey: "grid.coverWidth")
        return stored == 0 ? 200 : CGFloat(min(280, max(140, stored)))
    }
    static let spacing: CGFloat = 20        // gap between columns
    static let rowSpacing: CGFloat = 24     // gap between rows
    static let hPadding: CGFloat = 30       // grid horizontal inset
    static var shelfWidth: CGFloat { tileTarget }
    static func coverPixelSize(scale: CGFloat) -> Int {
        min(1024, max(1, Int(ceil(tileTarget * 1.5 * max(1, scale)))))
    }
    static let corner: CGFloat = 8          // cover corner radius
    static let badgeInset: CGFloat = 8      // keeps badges clear of the rounded corners
    static let badgeSize: CGFloat = 26
    static let panel = Color.white.opacity(0.06)   // faint cover backing panel
    static let hairline = Color.white.opacity(0.12) // default cover border

    /// Fixed-width columns that fit inside the shared horizontal inset.
    static func columns(_ width: CGFloat, target: CGFloat = tileTarget) -> [GridItem] {
        let count = max(1, Int((width - hPadding * 2 + spacing) / (target + spacing)))
        return Array(repeating: GridItem(.fixed(target), spacing: spacing), count: count)
    }
}

struct CoverSizeMenu: View {
    private struct Choice: Identifiable {
        let label: String
        let width: Double
        var id: Double { width }
    }
    @Binding var width: Double
    private let choices: [Choice] = [
        Choice(label: "Compact", width: 160), Choice(label: "Standard", width: 200), Choice(label: "Large", width: 240)
    ]

    var body: some View {
        Menu {
            Picker("Cover size", selection: $width) {
                ForEach(choices) { choice in
                    Text(choice.label).tag(choice.width)
                }
            }
        } label: { Image(systemName: "rectangle.grid.2x2") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .help("Cover size")
        .accessibilityLabel("Cover size")
    }
}

struct CardCornerBadge: View {
    let symbol: String
    var foreground: Color = .white
    var background: Color = .black.opacity(0.7)
    var slashed = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(foreground)
            .overlay {
                if slashed {
                    ZStack {
                        Rectangle().fill(background).frame(width: 4, height: 18)
                        Rectangle().fill(foreground).frame(width: 1.5, height: 18)
                    }
                    .rotationEffect(.degrees(-45))
                }
            }
            .frame(width: GridStyle.badgeSize, height: GridStyle.badgeSize)
            .background(background, in: Circle())
            .shadow(color: .black.opacity(0.3), radius: 2)
            .padding(GridStyle.badgeInset)
    }
}

enum CardTextAlignment: String, CaseIterable, Identifiable {
    case left, center, right
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var textAlignment: TextAlignment {
        switch self {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }
    var alignment: Alignment {
        switch self {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }
}

private struct CardCaptionAlignment: ViewModifier {
    @AppStorage("cards.textAlignment") private var alignment = CardTextAlignment.left
    func body(content: Content) -> some View {
        content.multilineTextAlignment(alignment.textAlignment)
            .frame(maxWidth: .infinity, alignment: alignment.alignment)
    }
}

extension View {
    func cardCaptionAlignment() -> some View { modifier(CardCaptionAlignment()) }
}

struct ChapterCardTitle: View {
    let title: String
    let pageCount: Int
    @AppStorage("cards.showChapterPageCount") private var showPageCount = true

    var body: some View {
        Text("\(Text(title))\(Text(showPageCount ? " (\(pageCount)p)" : "").foregroundColor(.white.opacity(0.55)))")
    }
}

/// Native surfaces shared by the sidebar, sheets, and floating controls.
/// Texture is static: no render loop or external shader dependency is needed.
struct AppSurface: View {
    enum Style { case sidebar, panel }
    var style: Style = .panel
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    static var edge: LinearGradient {
        LinearGradient(colors: [.white.opacity(0.18), .white.opacity(0.04)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var body: some View {
        ZStack {
            if style == .panel && !reduceTransparency {
                Rectangle().fill(.ultraThinMaterial)
            } else {
                Color(white: 0.065)
            }
            LinearGradient(colors: [Color(white: style == .sidebar ? 0.105 : 0.13),
                                    Color(white: 0.065), Color(white: 0.08)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .opacity(style == .sidebar || reduceTransparency ? 1 : 0.86)
            Canvas { context, size in
                // Stable, sparse grain stays subtle at any panel size.
                for index in 0..<900 {
                    let x = CGFloat((index * 73 + 19) % 997) / 997 * size.width
                    let y = CGFloat((index * 137 + 53) % 991) / 991 * size.height
                    context.fill(Path(CGRect(x: x, y: y, width: 1, height: 1)),
                                 with: .color(.white.opacity(0.025)))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The standard cover container: a fixed 2:3 rounded panel with the app's backing/stroke and the
/// cover clipped inside. `content` fills the tile (put the cover image and any corner badges here).
struct CoverTile<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    var width: CGFloat? = nil                       // fixed width (shelves) or nil to fill the cell
    var borderColor: Color = GridStyle.hairline
    var borderWidth: CGFloat = 1
    @ViewBuilder var content: () -> Content

    var body: some View {
        Color.clear
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .frame(width: width)
            .overlay { content() }
            .background(GridStyle.panel)
            .brightness(hovering ? 0.08 : 0)
            .clipShape(RoundedRectangle(cornerRadius: GridStyle.corner))
            .contentShape(RoundedRectangle(cornerRadius: GridStyle.corner))
            .overlay(RoundedRectangle(cornerRadius: GridStyle.corner)
                .strokeBorder(borderColor, lineWidth: borderWidth))
            .overlay {
                RoundedRectangle(cornerRadius: GridStyle.corner)
                    .inset(by: borderWidth + 1)
                    .strokeBorder(AppSurface.edge, lineWidth: 1)
                    .opacity(hovering ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(hovering ? 0.45 : 0.2),
                    radius: hovering ? 10 : 4, x: 0, y: hovering ? 5 : 2)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hovering)
            .onHover { hovering = $0 }
    }
}

/// Give aspect-fill images the tile's exact bounds before clipping. A wide page's
/// intrinsic width must not influence its placement within a portrait chapter tile.
/// Standard covers keep their right edge. Horizontal covers turn counterclockwise and fill
/// the portrait tile, cropping centrally as needed. Portrait variant covers stay upright.
struct CroppedCoverImage: View {
    let image: CGImage
    var comicKey: String? = nil
    private var horizontal: Bool { ComicFormatStore.shared.isHorizontal(comicKey) }
    var body: some View {
        GeometryReader { bounds in
            if horizontal {
                let rotated = image.width > image.height
                Image(decorative: image, scale: 1)
                    .resizable().interpolation(.medium).scaledToFill()
                    .frame(width: rotated ? bounds.size.height : bounds.size.width,
                           height: rotated ? bounds.size.width : bounds.size.height)
                    .rotationEffect(.degrees(rotated ? -90 : 0))
                    .frame(width: bounds.size.width, height: bounds.size.height)
                    .clipped()
            } else {
                Image(decorative: image, scale: 1)
                    .resizable().interpolation(.medium).scaledToFill()
                    .frame(width: bounds.size.width, height: bounds.size.height, alignment: .trailing)
                    .contentShape(Rectangle())
                    .clipped()
            }
        }
        .task(id: "\(comicKey ?? "")|\(ComicFormatStore.shared.generation)") {
            if let comicKey { await ComicFormatStore.shared.load(comicKey) }
        }
    }
}

/// Checked in native context menus; the saved preference belongs to the issue, not a series.
struct ComicFormatMenu: View {
    let comicKey: String
    var body: some View {
        Toggle("Horizontal comic", isOn: Binding(
            get: { ComicFormatStore.shared.isHorizontal(comicKey) },
            set: { enabled in OrganizationPrompt.perform { try ComicFormatStore.shared.setHorizontal(enabled, for: comicKey) } }
        ))
        .task(id: comicKey) { await ComicFormatStore.shared.load(comicKey) }
    }
}

/// Local series defaults are inherited by issues added later. Applying a series choice also
/// clears current descendant overrides, while individual issues can subsequently opt out.
struct ComicSeriesFormatMenu: View {
    @Environment(LibraryModel.self) private var library
    let folder: URL
    private var key: String { folder.standardizedFileURL.path }
    var body: some View {
        Toggle("Horizontal comics", isOn: Binding(
            get: { ComicFormatStore.shared.isHorizontal(key) },
            set: { enabled in
                let keys = library.comics.map(\.readingKey)
                OrganizationPrompt.perform {
                    try ComicFormatStore.shared.setHorizontal(enabled, forSeries: folder, comicKeys: keys)
                }
            }
        ))
        .help("Apply to all issues in this folder. Newly added issues inherit this format too.")
        .task(id: key) { await ComicFormatStore.shared.load(key) }
    }
}

/// A downsampled cover image that loads through the correct cache — local files via `ThumbnailCache`,
/// remote URLs via `RemoteImageCache` — retrying transient failures before falling back to
/// `placeholder`. This is the one thumbnail renderer used across the whole app.
struct CoverImage<Placeholder: View>: View {
    let url: URL?
    var maxPixel: Int? = nil
    var comicKey: String? = nil
    @Environment(\.displayScale) private var displayScale
    private var requestedPixelSize: Int { maxPixel ?? GridStyle.coverPixelSize(scale: displayScale) }
    var retries: Int = 1
    /// Optional last resort: when the primary `url` never loads (e.g. a guessed cover whose filename
    /// is wrong), this resolves the *real* URL (possibly via network) and loads that instead of
    /// giving up. Only invoked after `url`'s retries are exhausted.
    var resolveFallback: (() async -> URL?)? = nil
    var resource: PluginResourceRequest? = nil
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var loaded: (String?, CGImage)?
    @State private var gaveUp = false

    var body: some View {
        let key = (resource ?? url.map { PluginResourceRegistry.shared.request(for: $0) })?.cacheKey(maxPixel: requestedPixelSize)
        let resident = preview(key: key)
        Group {
            if let cg = loaded?.0 == key ? loaded?.1 ?? resident : resident {
                CroppedCoverImage(image: cg, comicKey: comicKey)
            } else if url != nil && !gaveUp {
                ZStack {
                    GridStyle.panel
                    ProgressView().controlSize(.small)
                }
            } else {
                placeholder()
            }
        }
        .task(id: key) {
            if loaded?.0 != key { loaded = nil }
            gaveUp = false
            if let comicKey { await ComicFormatStore.shared.load(comicKey) }
            // Covers can transiently fail — a burst (e.g. a whole issue grid at once) gets the CDN
            // rate-limiting (429). Retry with capped backoff + jitter so the burst desynchronizes
            // and later attempts outlast the throttle window, rather than giving up early.
            if let url, await tryLoad(url, key: key) { return }
            if Task.isCancelled { return }
            // Primary exhausted (or absent) — resolve the real URL as a last resort, then load it.
            if let resolveFallback, let real = await resolveFallback(), real != url,
               await tryLoad(real, key: key) { return }
            if !Task.isCancelled { gaveUp = true }
        }
        .onDisappear { loaded = nil }
    }

    private func preview(key: String?) -> CGImage? {
        if resource == nil, let url, url.isFileURL {
            return ThumbnailCache.shared.preview(url, pixels: requestedPixelSize)
        }
        guard let key else { return nil }
        return RemoteImageCache.shared.preview(key: key)
    }

    /// Try to load `url`, retrying with capped backoff + jitter; sets `cg` and returns true on
    /// success. Returns false without retrying on a **definitive 404** (a wrong/guessed URL will
    /// never load, so the caller should fall back at once) or on cancellation.
    private func tryLoad(_ url: URL, key: String?) async -> Bool {
        for attempt in 0...max(0, retries) {
            guard !Task.isCancelled else { return false }
            let r = await loadResource(url)
            guard !Task.isCancelled else { return false }
            if let cg = r.image { loaded = (key, cg); return true }
            if r.notFound || Task.isCancelled { return false }   // don't retry a definitive miss
            if attempt < retries {
                let base = min(1500, 300 * (attempt + 1))
                try? await Task.sleep(for: .milliseconds(base + Int.random(in: 0...250)))
            }
        }
        return false
    }

    private func loadResource(_ target: URL) async -> (image: CGImage?, notFound: Bool) {
        if let resource, target == url {
            return await RemoteImageCache.shared.result(for: resource, maxPixel: requestedPixelSize)
        }
        return await Self.load(target, maxPixel: requestedPixelSize)
    }

    /// Local files → `ThumbnailCache`; remote URLs → `RemoteImageCache`. Both downsample + cache.
    /// `notFound` marks a definitive 404 (remote only) so retries can be skipped.
    static func load(_ url: URL, maxPixel: Int) async -> (image: CGImage?, notFound: Bool) {
        if url.isFileURL {
            return (await ThumbnailCache.shared.thumbnail(for: url, maxPixel: maxPixel), false)
        }
        return await RemoteImageCache.shared.result(for: url, maxPixel: maxPixel)
    }
}

/// Equal side columns keep search centered regardless of title length or action count.
struct SectionToolbar<Location: View, Search: View, Actions: View>: View {
    @ViewBuilder var location: () -> Location
    @ViewBuilder var search: () -> Search
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        GeometryReader { geometry in
            let width = max(0, geometry.size.width - GridStyle.hPadding * 2)
            let searchWidth = min(360, width * 0.38)
            let sideWidth = max(0, (width - searchWidth - 24) / 2)
            HStack(spacing: 12) {
                location().lineLimit(1).frame(width: sideWidth, alignment: .leading).clipped()
                search().frame(width: searchWidth)
                actions().frame(width: sideWidth, alignment: .trailing)
            }
            .frame(maxHeight: .infinity)
            .padding(.horizontal, GridStyle.hPadding)
        }
        .frame(height: 50)
        .buttonStyle(.borderless)
        .tint(.white)
        .background(Color.black)
        .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.1)).frame(height: 1) }
    }
}

/// Shared one-line section label: title on the left, its count or context on the right.
struct SectionHeading: View {
    let title: String
    var detail: String? = nil

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.tail)
            if let detail {
                Spacer(minLength: 4)
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }
}

extension Notification.Name {
    static let refreshCurrentSection = Notification.Name("refreshCurrentSection")
    static let toggleNavigationSidebar = Notification.Name("toggleNavigationSidebar")
    static let sidebarDidNavigate = Notification.Name("sidebarDidNavigate")
    static let browseBack = Notification.Name("browseBack")
    static let focusNavigationSearch = Notification.Name("focusNavigationSearch")
}

/// The menu dispatches to the active window or sheet's refresh action.
struct SectionRefreshAction {
    var perform: () -> Void
    func callAsFunction() { perform() }
}
private struct SectionRefreshKey: FocusedValueKey {
    typealias Value = SectionRefreshAction
}
extension FocusedValues {
    var sectionRefresh: SectionRefreshAction? {
        get { self[SectionRefreshKey.self] }
        set { self[SectionRefreshKey.self] = newValue }
    }
}

/// Shows the web-style pointing-hand cursor while the pointer is over a clickable element,
/// and restores the arrow on exit. Uses `set()` (not push/pop) to avoid a stuck cursor when
/// lazy cells are destroyed mid-hover.
struct PointingHandCursor: ViewModifier {
    func body(content: Content) -> some View {
        // onContinuousHover re-asserts the cursor on every move, so it persists while the pointer
        // is over the element (a one-shot onHover + set() gets reset to the arrow on mouse-move).
        content.onContinuousHover { phase in
            switch phase {
            case .active: NSCursor.pointingHand.set()
            case .ended: NSCursor.arrow.set()
            }
        }
    }
}

extension View {
    /// Show the pointing-hand cursor on hover (for clickable elements).
    func pointingHandCursor() -> some View { modifier(PointingHandCursor()) }
}
