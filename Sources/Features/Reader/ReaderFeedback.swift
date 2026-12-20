import SwiftUI
import AppKit

@MainActor @Observable final class ReaderFeedback {
    // Page counter caption (toggled with H, off by default).
    private(set) var captionOpacity = 0.0
    private var captionTask: Task<Void, Never>?
    private(set) var captionEnabled = false

    // Transient status toast (chapter actions).
    private(set) var toast = ""
    private(set) var toastOpacity = 0.0
    private var toastTask: Task<Void, Never>?

    func cancel() {
        captionTask?.cancel()
        captionTask = nil
        toastTask?.cancel()
        toastTask = nil
        captionOpacity = 0
        toastOpacity = 0
    }

    func flashCaption() {
        guard captionEnabled else { return }

        captionTask?.cancel()
        withAnimation(.easeOut(duration: 0.15)) {
            captionOpacity = 1
        }

        captionTask = Task { [self] in
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }

            withAnimation(.easeIn(duration: 0.5)) {
                captionOpacity = 0
            }
        }
    }

    func toggleCaption() {
        captionEnabled.toggle()

        if captionEnabled {
            flashCaption()
        } else {
            captionTask?.cancel()
            captionTask = nil
            withAnimation(.easeIn(duration: 0.25)) {
                captionOpacity = 0
            }
        }
    }

    func flashToast(_ text: String) {
        toast = text
        toastTask?.cancel()

        withAnimation(.easeOut(duration: 0.15)) {
            toastOpacity = 1
        }

        toastTask = Task { [self] in
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }

            withAnimation(.easeIn(duration: 0.5)) {
                toastOpacity = 0
            }
        }
    }
}

struct ReaderPinnedOverlays: View {
    @Environment(AppModel.self) private var model
    let feedback: ReaderFeedback
    let isPortrait: Bool

    private func pill(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.black.opacity(0.55), in: Capsule())
    }

    /// Distance of a pinned pill's center from the window edge it hugs.
    private let overlayMargin: CGFloat = 60

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size

            captionPill
                .rotationEffect(isPortrait ? .degrees(90) : .zero)
                .position(
                    isPortrait
                        ? CGPoint(x: size.width - overlayMargin, y: size.height / 2)
                        : CGPoint(x: size.width / 2, y: size.height - overlayMargin)
                )

            toastPill
                .rotationEffect(isPortrait ? .degrees(90) : .zero)
                .position(
                    isPortrait
                        ? CGPoint(x: overlayMargin, y: size.height / 2)
                        : CGPoint(x: size.width / 2, y: overlayMargin)
                )
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var captionPill: some View {
        if model.currentName != nil {
            HStack(spacing: 8) {
                if model.isCurrentChapter {
                    Circle()
                        .fill(.red)
                        .frame(width: 11, height: 11)
                }

                Text(model.counter)
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.black.opacity(0.55), in: Capsule())
            .opacity(feedback.captionOpacity)
        }
    }

    @ViewBuilder
    private var toastPill: some View {
        if !feedback.toast.isEmpty {
            pill(feedback.toast)
                .opacity(feedback.toastOpacity)
        }
    }
}
