import SwiftUI
import AppKit

/// The app's keyboard-shortcuts cheat sheet, shown by ⌘/ (menu) or ? (reader). Tapping the
/// dimmed backdrop, or pressing Esc/?, dismisses it. Shared by `RootView` and the reader.
struct ShortcutsOverlay: View {
    var onClose: () -> Void = {}

    private let rows: [(String, String)] = [
        ("← ↑", "Previous page"),
        ("→ ↓ Space", "Next page"),
        ("Home / End", "First / Last page"),
        ("Shift + arrows", "Previous / Next chapter"),
        ("0–9 (row or keypad)", "Jump immediately; combine digits within 1 second"),
        ("Numbers, no chapters", "Issue number in the same folder"),
        ("Enter / Backspace / Esc", "Confirm / edit / cancel number"),
        ("⌘R", "Refresh current section"),
        ("O / P", "First / Last page of comic"),
        ("Q / W", "First / Last page of chapter"),
        ("⌘C", "Copy current page image"),
        ("C", "Toggle chapter"),
        ("T", "Chapter thumbnails"),
        ("+  −", "Zoom in / out (fit)"),
        ("Double-click", "Zoom to point"),
        ("Drag / arrows (zoomed)", "Pan"),
        ("Z", "Fit to screen / cycle fit mode"),
        ("H", "Toggle page number"),
        ("R", "Horizontal / Vertical view"),
        ("Shift + R", "Change default Horizontal / Vertical view"),
        ("F", "Toggle fullscreen"),
        ("⌘O", "Open file, folder, or archive"),
        ("⌘/", "Toggle this help"),
    ]

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea().onTapGesture(perform: onClose)
            VStack(alignment: .leading, spacing: 9) {
                Text("Keyboard Shortcuts").font(.title2.bold()).padding(.bottom, 4)
                ForEach(rows, id: \.0) { key, desc in
                    HStack(spacing: 16) {
                        Text(key).font(.system(.body, design: .monospaced))
                            .frame(width: 170, alignment: .leading)
                        Text(desc).foregroundStyle(.secondary)
                    }
                }
                Text("Press ⌘/ or Esc to close").font(.footnote)
                    .foregroundStyle(.secondary).padding(.top, 6)
            }
            .padding(28)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
        .transition(.opacity)
    }
}

/// Full-screen launch splash: app icon + name on black, shown while the window sizes and the
/// first library scan runs. Fades out from `RootView`.
struct SplashView: View {
    private var appName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? "Comic Viewer"
    }

    var body: some View {
        ZStack {
            Color.black
            VStack(spacing: 20) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().interpolation(.high)
                    .frame(width: 132, height: 132)
                Text(appName)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
                ProgressView()
                    .controlSize(.small).tint(.white.opacity(0.7))
            }
        }
        .ignoresSafeArea()
    }
}

/// Reader clock, positioned in reading coordinates by ContentView. Hidden by default.
struct InterfaceClock: View {
    @AppStorage("interface.showClock") private var showClock = false
    @AppStorage("interface.clockPosition") private var position = "right"
    var body: some View {
        if showClock {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(context.date, style: .time)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: position == "left" ? .leading : position == "center" ? .center : .trailing)
                    .padding(.horizontal, 16).padding(.top, 3)
            }.allowsHitTesting(false).accessibilityLabel("Clock")
        }
    }
}
