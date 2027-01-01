import SwiftUI
import AppKit

struct ReaderChapterPanel: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(LibraryModel.self) private var library
    @State private var confirmDeleteReadChapters = false
    @State private var isTrimmingArchive = false
    @State private var archiveEditError: String?
    @Binding var showChapterGrid: Bool
    @Binding var chapterGridPage: Int
    let thumbCache: ThumbnailCache
    let flashToast: (String) -> Void
    let isPortrait: Bool

    func body(content: Content) -> some View {
        content
            .overlay {
                if showChapterGrid {
                    ReaderOrientedOverlay(isPortrait: isPortrait) { chapterGrid }
                }
            }
            .confirmationDialog(
                deleteReadTitle,
                isPresented: $confirmDeleteReadChapters,
                titleVisibility: .visible
            ) {
                Button(deleteReadButtonTitle, role: .destructive) {
                    deleteReadChapters()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(deleteReadMessage)
            }
            .alert("Archive editing", isPresented: Binding(
                get: { archiveEditError != nil },
                set: { if !$0 { archiveEditError = nil } }
            )) {
                Button("OK", role: .cancel) { archiveEditError = nil }
            } message: {
                Text(archiveEditError ?? "")
            }
    }

    private var chapterGrid: some View {
        ChapterGridOverlay(
            entries: model.chapterEntries,
            comicKey: model.currentComicKey,
            currentIndex: model.index,
            totalPageCount: model.items.count,
            cache: thumbCache,
            isPortrait: isPortrait,
            pageIndex: $chapterGridPage,
            onSelect: { index in
                model.goTo(index: index)
                withAnimation(.easeInOut(duration: 0.12)) {
                    showChapterGrid = false
                }
            },
            onClose: {
                withAnimation(.easeInOut(duration: 0.12)) {
                    showChapterGrid = false
                }
            },
            onRename: { index, name in model.renameChapter(atIndex: index, to: name) },
            onDelete: { index in model.deleteChapter(atIndex: index) },
            previousPageCount: pagesBeforeCurrent,
            onDeletePrevious: canTrimCurrentArchive ? {
                confirmDeleteReadChapters = true
            } : nil
        )
        .overlay {
            if isTrimmingArchive {
                ZStack {
                    Color.black.opacity(0.72)
                    VStack(spacing: 12) {
                        ProgressView().tint(.white)
                        Text("Preparing trimmed archive…")
                            .font(.callout)
                    }
                    .foregroundStyle(.white)
                    .padding(24)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
        .transition(.opacity)
    }

    private var trimRequest: ReaderArchiveEditor.Request? {
        .init(key: model.currentComicKey, index: model.index, pages: model.items)
    }

    private var pagesBeforeCurrent: Int { trimRequest?.index ?? 0 }
    private var canTrimCurrentArchive: Bool { !isTrimmingArchive && trimRequest != nil }

    private var deleteReadTitle: String {
        "Delete \(pagesBeforeCurrent) page\(pagesBeforeCurrent == 1 ? "" : "s") before this page?"
    }

    private var deleteReadButtonTitle: String {
        "Delete \(pagesBeforeCurrent) previous page\(pagesBeforeCurrent == 1 ? "" : "s")"
    }

    private var deleteReadMessage: String {
        guard let key = model.currentComicKey else { return "This cannot be undone." }
        if URL(fileURLWithPath: key).pathExtension.lowercased() == "cbr" {
            return "Every page before the current page will be removed, including the cover and front matter. This page and everything after it will remain. The app will create a trimmed CBZ, then delete the original CBR."
        }
        return "Every page before the current page will be removed, including the cover and front matter. This page and everything after it will remain. The original CBZ will be deleted after the trimmed archive is verified."
    }

    private func deleteReadChapters() {
        guard !isTrimmingArchive, let request = trimRequest else { return }
        let editor = AppDependencies.archiveEditor(model: model, library: library)
        isTrimmingArchive = true
        Task { @MainActor in
            defer { isTrimmingArchive = false }
            do {
                let completion = try await editor.deletePrevious(request)
                showChapterGrid = false
                if let retained = completion.result.retainedOriginalURL {
                    flashToast("Trimmed, but couldn’t remove original: \(retained.lastPathComponent)")
                } else {
                    flashToast("Deleted \(completion.result.removedPageCount) pages · original removed")
                }
                if let warning = completion.stateWarning {
                    archiveEditError = "Archive trimmed, but reading progress could not be saved. \(warning)"
                }
            } catch {
                archiveEditError = error.localizedDescription
            }
        }
    }
}
