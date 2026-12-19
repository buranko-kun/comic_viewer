import SwiftUI
import AppKit

/// Remembers where online downloads should be saved.
///
/// The default destination keeps the existing automatic filing behavior: the first library folder
/// is used and SeriesMapper can place the comic into a series folder. A custom destination bypasses
/// automatic series filing and saves directly into the chosen folder.
@MainActor
@Observable
final class DownloadDestinationStore {
    static let shared = DownloadDestinationStore()

    private static let defaultsKey = "downloadDestinationPath"

    private(set) var customFolder: URL?

    init() {
        if let path = UserDefaults.standard.string(forKey: Self.defaultsKey), !path.isEmpty {
            customFolder = URL(fileURLWithPath: path, isDirectory: true)
        }
    }

    var isCustom: Bool { customFolder != nil }

    var displayName: String {
        customFolder?.path ?? "Library (automatic)"
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose Download Folder"

        if let current = customFolder {
            panel.directoryURL = current
        }

        guard panel.runModal() == .OK, let url = panel.url else { return }

        let folder = url.standardizedFileURL
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        customFolder = folder
        UserDefaults.standard.set(folder.path, forKey: Self.defaultsKey)
    }

    func resetToAutomatic() {
        customFolder = nil
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
    }

    func openInFinder() {
        if let folder = customFolder {
            NSWorkspace.shared.open(folder)
        } else if let folder = LibraryModel.shared.folders.first {
            NSWorkspace.shared.open(folder)
        }
    }
}

/// Shared queue button used throughout the app chrome. The badge reflects downloading + queued
/// jobs and opens the same live Downloads panel from any major section.
struct DownloadQueueButton: View {
    var showLabel = false
    @State private var manager = DownloadManager.shared
    @State private var showDownloads = false

    var body: some View {
        Button {
            showDownloads = true
        } label: {
            HStack(spacing: 12) {
            Image(systemName: "arrow.down.circle")
                .activeTransferBadge(manager.activeCount)
                if showLabel { Text("Downloads"); Spacer(minLength: 0) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .pointingHandCursor()
        .sheet(isPresented: $showDownloads) {
            DownloadsView()
        }
    }
}

/// One place for active file downloads and torrent transfers.
struct TransfersQueueButton: View {
    var showLabel = false
    @State private var downloads = DownloadManager.shared
    @State private var torrents = TorrentManager.shared
    @State private var showTransfers = false

    private var activeCount: Int { downloads.activeCount + torrents.activeCount }

    var body: some View {
        Button { showTransfers = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle")
                    .overlay(alignment: .topTrailing) {
                        if activeCount > 0 {
                            Text("\(activeCount)")
                                .font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(.red, in: Capsule()).offset(x: 8, y: -8)
                        }
                    }
                if showLabel { Text("Transfers"); Spacer(minLength: 0) }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.borderless).pointingHandCursor()
        .sheet(isPresented: $showTransfers) { TransfersView() }
    }
}

private struct TransfersView: View {
    private enum Tab: String, CaseIterable { case downloads = "Downloads", torrents = "Torrents" }
    @State private var tab: Tab = .downloads

    var body: some View {
        VStack(spacing: 0) {
            Picker("Transfer type", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).frame(maxWidth: 260).padding(.vertical, 10)
            Divider().overlay(.white.opacity(0.12))
            Group {
                switch tab {
                case .downloads: DownloadsView()
                case .torrents: TorrentsView()
                }
            }
        }
        .background(AppSurface()).preferredColorScheme(.dark)
    }
}

extension View {
    func activeTransferBadge(_ count: Int) -> some View {
        overlay(alignment: .topTrailing) {
            if count > 0 {
                Text("\(count)")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(.red, in: Capsule())
                    .offset(x: 8, y: -8)
            }
        }
    }
}
