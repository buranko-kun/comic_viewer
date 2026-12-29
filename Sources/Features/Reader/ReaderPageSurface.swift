import SwiftUI
import AppKit

struct ReaderPageSurface: View {
    @Environment(AppModel.self) private var model
    let readerSettings: ReaderSettings
    let viewport: ReaderViewport
    let menu: () -> [ReaderMenuItem]
    @State private var showSlowPageLoading = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if readerSettings.readingLayout == .continuous, !model.items.isEmpty, !model.isOpening {
                NativeContinuousComicReader(model: model, makeContextMenu: {
                    NativeReaderContextMenu(items: menu())
                }).id(model.openGeneration)
            } else if let image = model.current {
                ReaderPageCanvas(image: image, rotate: model.readingPortrait,
                                 fitWide: readerSettings.fitWideToWidth, viewport: viewport)
                .overlay(alignment: .topTrailing) {
                    if showSlowPageLoading {
                        ProgressView().controlSize(.small).padding(12)
                            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                            .padding(16)
                    } else if model.canRetryPage {
                        Button("Retry full quality") { model.retryPage() }
                            .buttonStyle(.borderedProminent).padding(16)
                    }
                }
            } else if model.isOpening || model.isLoadingPage {
                VStack(spacing: 16) {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)

                    Text(model.isOpening ? "Opening \(model.openingName ?? "comic")…" : "Loading page \(model.index + 1)…")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 360)
                }
            } else if let failed = model.failedName {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)

                    Text("Couldn't open \(failed)")
                        .font(.headline)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)

                    Text(model.failedURL?.isFileURL == false ? "This page could not be loaded. Check your connection or source session, then retry." : "The file may be damaged, or in a format that can't be read.")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.45))

                    if model.canRetryPage {
                        Button("Retry page") { model.retryPage() }.buttonStyle(.borderedProminent)
                    }
                    if let url = model.failedURL, url.isFileURL {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        } label: {
                            Label("Show in Finder", systemImage: "folder")
                        }
                        .buttonStyle(.bordered)
                        .tint(.white)
                        .padding(.top, 4)
                    }
                }
                .foregroundStyle(.white.opacity(0.7))
                .padding(40)
            } else {
                Text("Open an image  (⌘O)")
                    .font(.title2)
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
        .task(id: model.isLoadingPage) {
            showSlowPageLoading = false
            guard model.isLoadingPage else { return }
            do {
                try await Task.sleep(for: .seconds(3))
                guard model.isLoadingPage else { return }
                showSlowPageLoading = true
            } catch {
                // A page finished loading before the delay elapsed.
            }
        }
    }
}
