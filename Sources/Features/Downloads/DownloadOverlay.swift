import SwiftUI

/// Renders a collection item's cover from either the remote cache (https) or the thumbnail
/// cache (local file), matching the rest of the app's cover look.
struct DownloadOverlay: View {
    let item: CollectionItem
    var hovering = false
    @Environment(DownloadManager.self) private var dl

    var body: some View {
        ZStack {
            if item.kind == .online {
                if let comic = item.remoteComic, comic.canRead, !comic.opensCatalog,
                   let entry = dl.offlineStore.displayEntry(for: comic) {
                    VStack {
                        Spacer()
                        HStack(spacing: 5) {
                            Label("Offline", systemImage: "checkmark.icloud").font(.caption2)
                            Spacer()
                            Button { dl.removeOffline(entry) } label: {
                                Image(systemName: "trash").font(.caption)
                                    .frame(width: GridStyle.badgeSize, height: GridStyle.badgeSize)
                            }
                            .buttonStyle(.plain).help("Remove offline copy from disk").pointingHandCursor()
                        }
                        .foregroundStyle(.white).padding(GridStyle.badgeInset).background(.black.opacity(0.75))
                    }
                    readHint
                } else if dl.hasCompletedDownload(for: item) {
                    stateLabel(dl.isUnavailableDownload(for: item) ? "Location unavailable" : "Downloaded",
                               symbol: dl.isUnavailableDownload(for: item) ? "externaldrive.badge.xmark" : "checkmark.circle.fill",
                               color: dl.isUnavailableDownload(for: item) ? .orange : .white)
                        .allowsHitTesting(false)
                    readHint
                } else if (item.remoteComic?.opensCatalog != true && (item.remoteComic?.canRead == true || !item.mirrors.isEmpty))
                            || dl.status(forItem: item.id) != .idle {
                    switch dl.status(forItem: item.id) {
                    case .idle:
                        corner("arrow.down.circle.fill", help: item.remoteComic?.canRead == true ? "Download for offline reading" : "Download") { dl.download(item) }
                    case .failed:
                        stateLabel("Download failed", symbol: "exclamationmark.circle.fill", color: .orange)
                            .allowsHitTesting(false)
                        corner("arrow.clockwise.circle.fill", help: "Retry download") { dl.download(item) }
                    case .queued:
                        stateLabel("Queued", symbol: "clock.fill").allowsHitTesting(false)
                        corner("xmark.circle.fill", help: "Cancel queued download") { dl.cancel(item.id) }
                    case .downloading(let fraction):
                        if fraction == nil {
                            stateLabel("Downloading…", symbol: "arrow.down").allowsHitTesting(false)
                        }
                        DownloadProgressBar(fraction: fraction).allowsHitTesting(false)
                    case .needsBrowser:
                        stateLabel("Browser required", symbol: "globe", color: .orange).allowsHitTesting(false)
                        corner("arrow.up.forward.circle.fill", help: "Open download page in browser") { dl.openInBrowser(item) }
                    case .done:
                        stateLabel("File missing", symbol: "exclamationmark.circle", color: .orange).allowsHitTesting(false)
                        corner("arrow.down.circle.fill", help: "Download again") { dl.download(item) }
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: GridStyle.corner))
    }

    private var readHint: some View {
        Group {
            if hovering {
                Label("Read", systemImage: "book.fill")
                    .font(.callout.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.black.opacity(0.8), in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
        }
    }

    private func stateLabel(_ title: String, symbol: String, color: Color = .white) -> some View {
        VStack {
            Spacer()
            HStack {
                Label(title, systemImage: symbol).font(.caption2.weight(.medium))
                    .foregroundStyle(color).padding(.horizontal, 8).padding(.vertical, 6)
                    .background(.black.opacity(0.85), in: Capsule())
                    .accessibilityLabel(title)
                Spacer(minLength: 32)
            }.padding(GridStyle.badgeInset)
        }
    }

    private func corner(_ system: String, help: String, _ action: @escaping () -> Void) -> some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                Button(action: action) {
                    HoverDownloadSymbol(systemName: system)
                        .font(.system(size: GridStyle.badgeSize)).foregroundStyle(.white)
                        .frame(width: GridStyle.badgeSize, height: GridStyle.badgeSize)
                        .shadow(radius: 2).padding(GridStyle.badgeInset)
                }
                .buttonStyle(.plain).pointingHandCursor().help(help)
            }
        }
    }
}

/// A thin red progress bar hugging the cover's bottom edge (over a faint track) — same look as the
/// reading-progress line — plus a small percentage pill so an active download reads at a glance.
/// A nil fraction (total unknown) shows a full faint track with a small spinner.
struct DownloadProgressBar: View {
    let fraction: Double?

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Rectangle().fill(.white.opacity(0.25))
                    Rectangle().fill(Color.red)
                        .frame(width: g.size.width * CGFloat(fraction ?? 0))
                }
            }
            .frame(height: 3)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .animation(.easeOut(duration: 0.2), value: fraction)
            if let f = fraction {
                Text("\(Int(f * 100))%")
                    .font(.caption2.weight(.bold)).foregroundStyle(.white)
                    .padding(.horizontal, 6).frame(height: GridStyle.badgeSize)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(GridStyle.badgeInset)
            } else {
                ProgressView().controlSize(.small).tint(.white)
                    .frame(width: GridStyle.badgeSize, height: GridStyle.badgeSize)
                    .background(.black.opacity(0.6), in: Circle())
                    .padding(GridStyle.badgeInset)
            }
        }
    }
}

/// One short gesture on hover; no idle animation or work for offscreen cards.
struct HoverDownloadSymbol: View {
    let systemName: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoverEvent = 0
    var body: some View {
        Image(systemName: systemName)
            .symbolEffect(.bounce, options: .nonRepeating, value: hoverEvent)
            .onHover { entered in
                if entered && !reduceMotion && systemName.hasPrefix("arrow.down") { hoverEvent += 1 }
            }
    }
}
