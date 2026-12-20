import SwiftUI
import AppKit

@MainActor final class ReaderNumberJump {
    private var numberInput = ReaderNumberInput()
    private var numberTask: Task<Void, Never>?
    private var numberToken = UUID()
    private var numberIssueContext: URL?
    private(set) var numberJumpGeneration: Int?

    func cancelNumberInput() {
        numberTask?.cancel()
        numberTask = nil
        numberInput.cancel()
        numberIssueContext = nil
        numberJumpGeneration = nil
        numberToken = UUID()
    }

    func handle(_ event: NSEvent, key: String, shift: Bool, model: AppModel, router: AppRouter,
                library: LibraryModel, grid: Binding<Bool>, flashToast: @escaping (String) -> Void) -> Bool {
        if let deadline = numberInput.deadline, ProcessInfo.processInfo.systemUptime >= deadline { cancelNumberInput() }
        if router.showShortcuts {
            cancelNumberInput()
        } else if !shift, key.utf8.count == 1, let byte = key.utf8.first, (48...57).contains(byte) {
            guard !event.isARepeat, (!model.isOpening || numberJumpGeneration == model.openGeneration),
                  !model.items.isEmpty || numberJumpGeneration == model.openGeneration else { return true }
            let now = ProcessInfo.processInfo.systemUptime
            if let deadline = numberInput.deadline, now >= deadline { cancelNumberInput() }
            if numberInput.digits.isEmpty, model.chapterEntries.isEmpty, model.isLocalSource,
               let key = model.currentComicKey {
                numberIssueContext = URL(fileURLWithPath: key)
            }
            numberInput.append(Int(byte - 48), at: now)
            scheduleNumberJump(model, router, library, grid, flashToast)
            return true
        } else if !numberInput.digits.isEmpty {
            if event.keyCode == 53 { cancelNumberInput(); flashToast("Number entry cleared"); return true }
            if event.keyCode == 36 || event.keyCode == 76 { cancelNumberInput(); return true }
            if event.keyCode == 51 {
                numberInput.removeLast(at: ProcessInfo.processInfo.systemUptime)
                if numberInput.digits.isEmpty { cancelNumberInput(); flashToast("Number entry cleared") }
                else {
                    scheduleNumberJump(model, router, library, grid, flashToast)
                }
                return true
            }
            cancelNumberInput()
        } else {
            // Also stop an issue inspection when another navigation command arrives.
            cancelNumberInput()
        }
        return false
    }

    private func scheduleNumberJump(_ model: AppModel, _ router: AppRouter, _ library: LibraryModel,
                                    _ grid: Binding<Bool>, _ flashToast: @escaping (String) -> Void) {
        numberTask?.cancel()
        let token = UUID()
        numberToken = token
        let generation = model.openGeneration
        guard let window = NSApp.keyWindow else { cancelNumberInput(); return }
        numberTask = Task { @MainActor [self] in
            guard !Task.isCancelled, token == numberToken else { return }
            guard router.route == .reader, generation == model.openGeneration,
                  NSApp.isActive, NSApp.keyWindow === window, NSApp.modalWindow == nil,
                  !(window.firstResponder is NSTextView), !grid.wrappedValue, !router.showShortcuts,
                  (!model.isOpening || numberJumpGeneration == model.openGeneration) else { cancelNumberInput(); return }
            guard var number = numberInput.resolve(maximum: Int.max) else { return }
            let chapters = model.chapterEntries
            if numberIssueContext == nil, !chapters.isEmpty {
                guard let resolved = numberInput.resolve(maximum: chapters.count) else { return }
                number = resolved
                model.jumpToChapter(orderedIndex: number - 1)
                flashToast("Chapter \(number) of \(chapters.count)")
                return
            }
            guard model.isLocalSource, let current = numberIssueContext else {
                flashToast("No chapters or local issue folder available."); return
            }
            do {
                let target: URL
                do {
                    target = try await NumberedIssueNavigator.shared.target(number: number, current: current, libraryRoots: library.folders)
                } catch NumberedIssueNavigator.Failure.outsideRange(let count) {
                    guard !Task.isCancelled, token == numberToken, generation == model.openGeneration,
                          let resolved = numberInput.resolve(maximum: count) else { return }
                    number = resolved
                    target = try await NumberedIssueNavigator.shared.target(number: number, current: current, libraryRoots: library.folders)
                }
                guard !Task.isCancelled, token == numberToken, generation == model.openGeneration,
                      router.route == .reader, NSApp.isActive, NSApp.keyWindow === window,
                      NSApp.modalWindow == nil, !(window.firstResponder is NSTextView),
                      !grid.wrappedValue, !router.showShortcuts, model.chapterEntries.isEmpty else { return }
                if target.path != model.currentComicKey || model.isOpening {
                    numberJumpGeneration = model.openGeneration + 1
                    router.openAdjacentIssue(ReadingListSupport.comic(at: target.path), startIndex: 0)
                } else { model.first() }
                flashToast("Issue \(number): \(target.deletingPathExtension().lastPathComponent)")
            } catch is CancellationError {
                // Leaving the reader or entering another number supersedes this request.
            } catch {
                guard !Task.isCancelled, token == numberToken else { return }
                flashToast(error.localizedDescription)
            }
        }
    }
}
