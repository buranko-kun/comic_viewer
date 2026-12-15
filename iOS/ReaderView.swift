import SwiftUI
import UIKit

struct ReaderView: View {
    let comic: ComicSummary
    @Environment(ServerConnection.self) private var connection
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var count = 0
    @State private var index = 0
    @State private var loaded = false
    @State private var lastObservedIndex = 0
    @State private var error: String?
    @State private var controlsVisible = true
    @State private var saveTask: Task<Void, Never>?
    @State private var readingSeconds: Double = 0
    @State private var visitedPages = Set<Int>()
    @State private var visibleImages = Set<Int>()
    @State private var scrollingImages = Set<Int>()
    @AppStorage("reader.continuousScrolling") private var continuousScrolling = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if loaded, count > 0, let client = connection.client {
                if continuousScrolling {
                    MobileContinuousReader(client: client, comicID: comic.id, count: count, index: $index,
                        onVisible: { page, visible in
                            if visible { scrollingImages.insert(page) } else { scrollingImages.remove(page) }
                        }, onTap: { controlsVisible.toggle() })
                } else {
                TabView(selection: $index) {
                    ForEach(0..<count, id: \.self) { page in
                        ZoomablePage(url: client.pageURL(comicId: comic.id, index: page, width: 1600),
                            onLoad: { visibleImages.insert(page) }, onTap: { controlsVisible.toggle() }).tag(page)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .ignoresSafeArea()
                }
            } else if let error {
                ContentUnavailableView {
                    Label("Couldn't open this comic", systemImage: "book.closed")
                } description: { Text(error) } actions: {
                    Button("Try again") { Task { await load() } }.buttonStyle(.borderedProminent)
                }
            } else if loaded {
                ContentUnavailableView("No pages found", systemImage: "book.closed",
                    description: Text("Check this comic in your Mac library."))
            } else { ProgressView("Opening comic…").tint(.white) }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if controlsVisible || !loaded || count == 0 {
                HStack(spacing: 14) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.down").font(.body.weight(.semibold))
                            .frame(width: 44, height: 44)
                            .background(.white.opacity(0.08), in: Circle())
                    }.accessibilityLabel("Close reader")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(comic.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Text(connection.progressSyncError ?? "READING").font(.caption2.weight(.medium)).tracking(1.5).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Menu {
                        Picker("Reading mode", selection: $continuousScrolling) {
                            Text("Pages").tag(false)
                            Text("Continuous scroll").tag(true)
                        }
                    } label: {
                        Image(systemName: continuousScrolling ? "scroll" : "book")
                            .frame(width: 44, height: 44)
                            .background(.white.opacity(0.08), in: Circle())
                    }.accessibilityLabel("Reading mode")
                }
                .foregroundStyle(.white).padding(.horizontal, 20).padding(.vertical, 8)
                .background(Color.black.opacity(0.9))
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if controlsVisible, loaded, count > 0 { readingControls }
        }
        .toolbar(.hidden, for: .navigationBar, .tabBar)
        .statusBarHidden(!controlsVisible)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: controlsVisible)
        .task { await load() }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                if loaded, scenePhase == .active, (continuousScrolling ? scrollingImages : visibleImages).contains(index) {
                    readingSeconds += 1; visitedPages.insert(index)
                }
            }
        }
        .onChange(of: index) { _, page in
            if loaded, page != lastObservedIndex { lastObservedIndex = page; scheduleSave() }
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { flushProgress() } }
        .onDisappear { flushProgress() }
    }

    private var readingControls: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Page \(index + 1) of \(count)").font(.subheadline.weight(.medium)).monospacedDigit()
                Spacer()
                Text("\(Int(Double(index + 1) / Double(count) * 100))%")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { Double(index) }, set: { index = Int($0.rounded()) }),
                   in: 0...Double(max(1, count - 1)), step: 1)
                .disabled(count < 2).accessibilityLabel("Reading page")
                .accessibilityValue("Page \(index + 1) of \(count)")
            HStack {
                Button { index = max(0, index - 1) } label: {
                    Label("Previous", systemImage: "chevron.left").frame(minHeight: 44)
                }.disabled(index == 0)
                Spacer()
                Text("Tap the page to hide controls").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button { index = min(count - 1, index + 1) } label: {
                    Image(systemName: "chevron.right").frame(width: 44, height: 44)
                }.disabled(index >= count - 1).accessibilityLabel("Next page")
            }
            .font(.subheadline.weight(.medium))
        }
        .padding(.horizontal, 24).padding(.top, 16).padding(.bottom, 4)
        .background(Color.black.opacity(0.92))
    }

    private func load() async {
        guard let client = connection.client else { return }
        loaded = false; error = nil
        do {
            let info = try await client.pages(comicId: comic.id)
            guard !Task.isCancelled else { return }
            count = max(0, info.count)
            index = max(0, min(connection.resumeIndex(comicID: comic.id, fallback: info.progress?.index ?? 0), max(0, count - 1)))
            lastObservedIndex = index
            loaded = true
        } catch {
            guard !Task.isCancelled else { return }
            self.error = (error as? ServerClient.ClientError)?.errorDescription ?? "Make sure your Mac is awake and on the same Wi-Fi, then try again."
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        guard count > 0 else { return }
        connection.queueProgress(comicID: comic.id, index: index, count: count, seconds: readingSeconds, visited: visitedPages.count)
        saveTask = Task {
            do { try await Task.sleep(for: .seconds(0.6)) } catch { return }
            connection.retryPendingProgress()
        }
    }

    private func flushProgress() {
        saveTask?.cancel()
        guard loaded, count > 0 else { return }
        connection.queueProgress(comicID: comic.id, index: index, count: count, seconds: readingSeconds, visited: visitedPages.count)
        connection.retryPendingProgress()
    }
}

/// A single page that fits width by default and supports pinch-zoom + drag when zoomed in.
private struct ZoomablePage: View {
    let url: URL
    var onLoad: () -> Void = {}
    var onTap: () -> Void = {}
    @State private var retryID = 0
    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag: CGSize = .zero

    var body: some View {
        SharingImage(url: url) { phase in
            switch phase {
            case .success(let img):
                let z = max(1, zoom * pinch)
                img.resizable().scaledToFit()
                    .onAppear(perform: onLoad)
                    .scaleEffect(z)
                    .offset(x: pan.width + drag.width, y: pan.height + drag.height)
                    .gesture(
                        MagnificationGesture()
                            .updating($pinch) { v, s, _ in s = v }
                            .onEnded { v in zoom = min(max(zoom * v, 1), 5); if zoom == 1 { pan = .zero } }
                    )
                    // Only intercept drags while zoomed in — otherwise let the TabView receive the
                    // one-finger swipe so a normal swipe turns the page.
                    .simultaneousGesture(
                        DragGesture()
                            .updating($drag) { v, s, _ in if zoom > 1 { s = v.translation } }
                            .onEnded { v in if zoom > 1 { pan.width += v.translation.width; pan.height += v.translation.height } },
                        including: zoom > 1 ? .all : .subviews
                    )
                    .simultaneousGesture(
                        TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { gesture in
                            switch gesture {
                            case .first:
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    if zoom > 1 { zoom = 1; pan = .zero } else { zoom = 2.5 }
                                }
                            case .second: onTap()
                            }
                        }
                    )
            case .failure:
                VStack(spacing: 14) {
                    Image(systemName: "wifi.exclamationmark").font(.largeTitle)
                    Text("This page couldn't load").font(.headline)
                    Button("Try again") { retryID += 1 }.buttonStyle(.bordered)
                }.foregroundStyle(.secondary)
            default:
                ProgressView().tint(.white)
            }
        }
        .id(retryID)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct MobileContinuousFrames: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

private struct MobileContinuousReader: View {
    let client: ServerClient
    let comicID: String
    let count: Int
    @Binding var index: Int
    let onVisible: (Int, Bool) -> Void
    let onTap: () -> Void
    @State private var visiblePage: Int?
    @State private var initialTarget: Int?

    init(client: ServerClient, comicID: String, count: Int, index: Binding<Int>,
         onVisible: @escaping (Int, Bool) -> Void, onTap: @escaping () -> Void) {
        self.client = client; self.comicID = comicID; self.count = count; _index = index
        self.onVisible = onVisible; self.onTap = onTap
        _initialTarget = State(initialValue: index.wrappedValue)
    }

    var body: some View {
        GeometryReader { viewport in
            let width = max(1, min(viewport.size.width, 1000))
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(0..<count, id: \.self) { page in
                            MobileScrollingPage(comicID: comicID, page: page, width: width,
                                onVisible: { onVisible(page, $0) }, onTap: onTap)
                                .background {
                                    GeometryReader { geometry in
                                        Color.clear.preference(key: MobileContinuousFrames.self,
                                            value: [page: geometry.frame(in: .named("mobile-continuous-pages"))])
                                    }
                                }
                                .id(page)
                        }
                    }
                    .frame(width: width).frame(maxWidth: .infinity)
                }
                .coordinateSpace(name: "mobile-continuous-pages")
                .onAppear { proxy.scrollTo(index, anchor: .top) }
                .onPreferenceChange(MobileContinuousFrames.self) { frames in
                    let line = min(80.0, viewport.size.height * 0.15)
                    guard let page = frames.first(where: { $0.value.minY <= line && $0.value.maxY > line })?.key else { return }
                    if let initialTarget, page != initialTarget { return }
                    initialTarget = nil
                    visiblePage = page
                    if index != page { index = page }
                }
                .onChange(of: index) { _, page in
                    if visiblePage != page { proxy.scrollTo(page, anchor: .top) }
                }
                .accessibilityLabel("Continuous comic reader")
            }
        }
    }
}

private struct MobileScrollingPage: View {
    @Environment(ServerConnection.self) private var connection
    let comicID: String
    let page: Int
    let width: CGFloat
    let onVisible: (Bool) -> Void
    let onTap: () -> Void
    @State private var image: UIImage?
    @State private var aspect: CGFloat = 2.0 / 3.0
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        ZStack {
            Color.black
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .accessibilityLabel("Page \(page + 1)")
                    .onTapGesture(perform: onTap)
            } else if failed {
                VStack(spacing: 12) {
                    Text("Page \(page + 1) couldn't load")
                    Button("Try again") { retry += 1 }.buttonStyle(.bordered)
                }.foregroundStyle(.secondary)
            } else { ProgressView("Page \(page + 1)").tint(.white) }
        }
        .frame(width: width, height: width / max(0.01, aspect))
        .clipped().contentShape(Rectangle())
        .task(id: retry) {
            failed = false
            do {
                let data = try await connection.scrollingPageData(comicID: comicID, page: page, width: 2000)
                try Task.checkCancellation()
                guard let loaded = UIImage(data: data), loaded.size.height > 0 else {
                    failed = true; return
                }
                aspect = loaded.size.width / loaded.size.height
                image = loaded; onVisible(true)
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .onDisappear { image = nil; onVisible(false) }
    }
}
