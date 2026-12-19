import AppKit

/// Hides the mouse pointer after 3 seconds of mouse inactivity while the app is active.
///
/// Mouse movement immediately reveals the cursor and restarts the three-second countdown. The
/// mouse-moved settings changed on the app's windows are restored when the app view disappears.
@MainActor
final class CursorAutohider {
    private var monitor: Any?
    private var idle: Task<Void, Never>?
    private let idleSeconds: Double = 3

    // Mouse-moved events are enabled on visible app windows and restored when this view disappears.
    private var trackedWindows: [(window: NSWindow, acceptsMouseMovedEvents: Bool)] = []
    private var keyWindowObserver: NSObjectProtocol?
    private var activationObserver: NSObjectProtocol?
    private var resignationObserver: NSObjectProtocol?

    func start() {
        stop(reveal: true)
        NSCursor.setHiddenUntilMouseMoves(false)

        NSApp.windows.filter(\.isVisible).forEach(trackWindow)

        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [
                .mouseMoved,
                .leftMouseDragged,
                .rightMouseDragged,
                .otherMouseDragged
            ]
        ) { [weak self] event in
            self?.mouseMoved(event)
            return event
        }

        keyWindowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                guard let self, let window = notification.object as? NSWindow else { return }
                self.trackWindow(window)
                self.bump()
            }
        }

        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.bump()
            }
        }

        resignationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.reveal()
            }
        }

        bump()
    }

    func stop() {
        stop(reveal: true)
    }

    private func stop(reveal: Bool) {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }

        idle?.cancel()
        idle = nil

        if let observer = keyWindowObserver {
            NotificationCenter.default.removeObserver(observer)
            keyWindowObserver = nil
        }

        if let observer = activationObserver {
            NotificationCenter.default.removeObserver(observer)
            activationObserver = nil
        }

        if let observer = resignationObserver {
            NotificationCenter.default.removeObserver(observer)
            resignationObserver = nil
        }

        for entry in trackedWindows {
            entry.window.acceptsMouseMovedEvents = entry.acceptsMouseMovedEvents
        }
        trackedWindows.removeAll()

        if reveal {
            NSCursor.setHiddenUntilMouseMoves(false)
        }
    }

    private func trackWindow(_ window: NSWindow?) {
        guard let window else { return }
        guard !trackedWindows.contains(where: { $0.window === window }) else { return }

        let previous = window.acceptsMouseMovedEvents
        window.acceptsMouseMovedEvents = true
        trackedWindows.append((window: window, acceptsMouseMovedEvents: previous))
    }

    private func mouseMoved(_ event: NSEvent) {
        guard NSApp.isActive else { return }
        trackWindow(event.window)
        bump()
    }

    private func reveal() {
        idle?.cancel()
        idle = nil
        NSCursor.setHiddenUntilMouseMoves(false)
    }

    /// Mouse movement immediately reveals the cursor and restarts the three-second countdown.
    private func bump() {
        guard NSApp.isActive else { return }

        NSCursor.setHiddenUntilMouseMoves(false)
        idle?.cancel()

        idle = Task { [weak self] in
            guard let self else { return }

            try? await Task.sleep(for: .seconds(self.idleSeconds))
            guard !Task.isCancelled else { return }

            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }
}
