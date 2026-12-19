import SwiftUI
import AppKit

struct DownloadBundleRequest: Identifiable {
    let url: URL
    let title: String
    let origin: AppRouter.ReaderOrigin
    var startIndex: Int? = nil
    var selectedID: String? = nil
    var id: String { url.standardizedFileURL.path }
}

/// Keep a multi-book download in its online context rather than opening an empty reader.
struct DownloadBundleView: View {
    let bundle: DownloadBundleRequest
    @Environment(AppRouter.self) private var router
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var books: [Comic] = []
    @State private var loading = true

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(TitleCleaner.clean(bundle.title)).font(.title3.bold()).lineLimit(2)
                    Text(loading ? "Checking download…" : books.isEmpty ? "Download contents" : "\(books.count) comics · Choose one to read")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([bundle.url]) }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(20)
            Divider()
            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if books.isEmpty {
                ContentUnavailableView {
                    Label("No readable comics found", systemImage: "book.closed")
                } description: {
                    Text("The download contains no supported comic archives or page images. You can inspect its files in Finder or return to the source for another download link.")
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 190))], spacing: 20) {
                        ForEach(books) { comic in
                            Button { router.openDownloadedChoice(comic, in: bundle) } label: {
                                VStack(alignment: .leading, spacing: 7) {
                                    CoverTile(borderColor: bundle.selectedID == comic.id ? .white.opacity(0.75) : GridStyle.hairline,
                                              borderWidth: bundle.selectedID == comic.id ? 2 : 1) {
                                        CollectionCover(item: CollectionItem(library: comic))
                                    }
                                    Text(comic.title).font(.callout.weight(.medium)).lineLimit(2).cardCaptionAlignment()
                                }
                            }
                            .buttonStyle(.plain).pointingHandCursor().help("Read \(comic.title)")
                            .id(comic.id)
                        }
                    }.padding(20)
                }
                .preservingVerticalScrollPosition("download-bundle:\(bundle.id)")
            }
        }
        .frame(width: 820, height: 620)
        .background(AppSurface()).preferredColorScheme(.dark)
        .task(id: bundle.id) {
            let worker = Task.detached(priority: .userInitiated) {
                FileScanner.downloadedBooks(in: bundle.url)
            }
            let urls = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
            guard !Task.isCancelled else { return }
            books = urls.map { ReadingListSupport.comic(at: $0.path, library: library) }
            loading = false
            if books.count == 1 {
                router.openDownloadedChoice(books[0], in: bundle, reopenChooser: false)
            }
        }
    }
}

/// The Downloads panel: every queued, in-flight, and finished download in one place, with
/// per-item cancel / retry / open-in-browser controls. Presented as a sheet from the Online view;
/// downloads keep running whether or not it's open. Styled to match the app (black, white, red).
struct DownloadsView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(DownloadManager.self) private var dl
    private var destination: DownloadDestinationStore { dl.destination }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(.white.opacity(0.12))
            if dl.jobs.isEmpty && dl.offlineStore.entries.isEmpty { empty } else { list }
        }
        .frame(width: 460, height: 520)
        .background(AppSurface())
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(AppSurface.edge, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .tint(.white)
        .focusedSceneValue(\.sectionRefresh, SectionRefreshAction { refresh() })
    }

    private func refresh() {
        dl.offlineStore.reload()
        library.rescan()
    }

    private var header: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Downloads").font(.headline).foregroundStyle(.white)
                    Text(summary).font(.caption2).foregroundStyle(.white.opacity(0.5))
                }
                Spacer()
                Button(action: refresh) { Image(systemName: "arrow.clockwise") }.help("Refresh (⌘R)")
                if dl.hasFinished {
                    Button("Clear finished") { dl.clearFinished() }
                        .buttonStyle(.borderless).pointingHandCursor()
                }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(PanelDoneButtonStyle())
            }

            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .foregroundStyle(.white.opacity(0.45))
                Text(destination.displayName)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer()

                Menu {
                    Button("Choose Download Folder…") {
                        destination.chooseFolder()
                    }
                    Button("Open Destination in Finder") {
                        destination.openInFinder(library: library)
                    }
                    Button("Open Offline Folder in Finder") {
                        let folder = dl.offlineStore.directory
                        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(folder)
                    }
                    if destination.isCustom {
                        Divider()
                        Button("Use Library (automatic)") {
                            destination.resetToAutomatic()
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.white.opacity(0.7))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .help("Download destination")
                .pointingHandCursor()
            }
            Text("Offline issues are saved in the app's storage.")
                .font(.caption2).foregroundStyle(.white.opacity(0.45))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 16)
    }

    private var summary: String {
        let active = dl.jobs.filter { if case .downloading = $0.status { return true }; return false }.count
        let queued = dl.jobs.filter {
            if case .queued = $0.status { return true }
            return false
        }.count

        if active == 0 {
            if queued > 0 { return "\(queued) queued" }
            let completed = dl.jobs.filter { $0.status == .done && !$0.isOffline }.count
            return "\(completed) downloaded · \(dl.offlineStore.entries.count) offline · \(dl.jobs.filter { $0.status == .failed || $0.status == .needsBrowser }.count) need attention"
        }

        if queued > 0 {
            return "\(active) active · \(queued) queued"
        }

        return "\(active) active"
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.down.circle").font(.system(size: 44))
                .foregroundStyle(.white.opacity(0.4))
            Text("No downloads yet").font(.title3.bold()).foregroundStyle(.white)
            Text("Tap the ⬇ on any online comic to download it here.")
                .font(.callout).foregroundStyle(.white.opacity(0.55))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(dl.jobs.filter { !$0.isOffline || $0.status != .done }) { job in
                    DownloadRow(job: job)
                    Divider().overlay(.white.opacity(0.08))
                }
                if !dl.offlineStore.entries.isEmpty {
                    Text("Available offline").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.65))
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 8)
                    ForEach(dl.offlineStore.entries) { entry in
                        DownloadRow(job: DownloadManager.Job(id: entry.comic.id, item: CollectionItem(remote: entry.comic), status: .done, added: entry.savedAt))
                        Divider().overlay(.white.opacity(0.08))
                    }
                }
            }
        }
    }
}

struct PanelDoneButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PanelDoneButton(configuration: configuration)
    }

    private struct PanelDoneButton: View {
        let configuration: ButtonStyle.Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(
                    (hovering || configuration.isPressed ? Color.red.opacity(0.82) : Color.white.opacity(0.10)),
                    in: RoundedRectangle(cornerRadius: 8)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(.white.opacity(hovering ? 0.22 : 0.10), lineWidth: 1)
                }
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.14), value: hovering)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
                .onHover { hovering = $0 }
                .pointingHandCursor()
        }
    }
}

/// One row in the Downloads panel: cover, title/source, a status line (with a progress bar while
/// downloading), and the action that fits its state.
private struct DownloadRow: View {
    @Environment(AppRouter.self) private var router
    let job: DownloadManager.Job
    @Environment(DownloadManager.self) private var dl
    @State private var showSourceSession = false
    private var plugin: SourcePlugin? {
        job.item.remoteComic?.sourceID.flatMap { SourcePluginStore.shared.plugin(id: $0) }
    }
    private var needsSourceSession: Bool {
        job.isOffline && (job.errorMessage?.contains("HTTP 403") == true || job.errorMessage?.contains("HTTP 401") == true)
    }

    var body: some View {
        HStack(spacing: 12) {
            if SourceErrorPresentation(job.errorMessage ?? "").statusCode == 403 {
                SourceVerificationIllustration()
                    .scaleEffect(0.4).frame(width: 64, height: 60)
            } else {
                CollectionCover(item: job.item)
                .frame(width: 40, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.12), lineWidth: 1))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(TitleCleaner.clean(job.item.title))
                    .font(.callout.weight(.medium)).foregroundStyle(.white).lineLimit(2)
                statusLine
                if let total = job.totalPages, let completed = job.completedPages, case .downloading = job.status {
                    Text("\(completed) of \(total) pages saved")
                        .font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.55))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            action
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .sheet(isPresented: $showSourceSession, onDismiss: { dl.retry(job.id) }) {
            if let plugin { SourcePluginSessionSheet(plugin: plugin) }
        }
    }

    @ViewBuilder private var statusLine: some View {
        switch job.status {
        case .queued:
            Text("Queued").font(.caption2).foregroundStyle(.white.opacity(0.5))
        case .downloading(let frac):
            HStack(spacing: 8) {
                if let frac {
                    DownloadFractionBar(fraction: frac).frame(width: 160)
                } else {
                    ProgressView().controlSize(.small)
                    Text(job.isOffline ? "Finding pages…" : "Downloading…")
                        .font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.6))
                }
            }
        case .done:
            Label(job.isOffline ? "Available offline" : "Downloaded", systemImage: "checkmark.circle.fill")
                .font(.caption2).foregroundStyle(.green)
        case .needsBrowser:
            Text(job.errorMessage ?? "No direct link — open in browser")
                .font(.caption2).foregroundStyle(.orange)
        case .failed:
            if SourceErrorPresentation(job.errorMessage ?? "").statusCode == 403 {
                Text("Error 403 · Open the source browser to reconnect.")
                    .font(.caption2).foregroundStyle(.orange)
                    .help(job.errorMessage ?? "")
            } else {
                Text(job.errorMessage ?? "Download failed. Retry or open the source in your browser.").font(.caption2).foregroundStyle(.orange)
            }
        case .idle:
            EmptyView()
        }
    }

    @ViewBuilder private var action: some View {
        switch job.status {
        case .queued, .downloading:
            iconButton("xmark.circle.fill", help: "Cancel") { dl.cancel(job.id) }
        case .failed, .needsBrowser:
            HStack {
                if !needsSourceSession { iconButton("arrow.clockwise.circle.fill", help: "Retry") { dl.retry(job.id) } }
                iconButton("arrow.up.forward.circle.fill", help: job.isOffline ? "Open source browser; retry when closed" : "Open in browser") {
                    if job.isOffline, plugin != nil { showSourceSession = true }
                    else { dl.openInBrowser(job.item) }
                }
            }
        case .done:
            if let comic = job.item.remoteComic, let entry = dl.offlineStore.entry(for: comic) {
                HStack {
                    iconButton("book", help: "Read offline") {
                        dismissPanelAndRead(entry)
                    }
                    iconButton("trash", help: "Remove offline copy from disk") { dl.removeOffline(entry) }
                }
            } else {
                iconButton("xmark.circle", help: "Remove from list") { dl.cancel(job.id) }
            }
        case .idle:
            EmptyView()
        }
    }

    private func iconButton(_ system: String, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system).font(.title3).foregroundStyle(.white.opacity(0.8))
        }
        .buttonStyle(.plain).help(help).pointingHandCursor()
    }

    @Environment(\.dismiss) private var dismiss
    private func dismissPanelAndRead(_ entry: OfflineComicStore.Entry) {
        dismiss()
        router.openComic(dl.offlineStore.readingComic(for: entry), origin: .home)
    }
}

/// Determinate progress: the fill represents completed work, never a looping activity effect.
struct DownloadFractionBar: View {
    let fraction: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var progress: Double { fraction.isFinite ? min(1, max(0, fraction)) : 0 }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule().fill(Color.red)
                    .frame(width: geometry.size.width * progress)
                Text("\(Int(progress * 100))%")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 18)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: progress)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Download progress")
        .accessibilityValue("\(Int(progress * 100)) percent")
    }
}
