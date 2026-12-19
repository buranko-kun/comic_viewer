import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct AppearanceSettingsTab: View {
    @AppStorage("interface.showClock") private var showClock = false
    @AppStorage("interface.clockPosition") private var clockPosition = "right"

    var body: some View {
        NativeSettingsForm(title: "Appearance", rows: [
            .section("clock", "Clock"),
            .toggle("show-clock", "Show clock", $showClock),
            .choice("clock-position", "Position", $clockPosition, [("left", "Top left"), ("center", "Top center"), ("right", "Top right")]).disabled(!showClock),
            .note("clock-help", "Display the time only while reading. Its position follows the reading rotation.")
        ])
    }
}

/// Preferences → Reader: how comics open and display.
struct ReaderTab: View {
    @State private var settings = ReaderSettings.shared

    var body: some View {
        @Bindable var s = settings
        return NativeSettingsForm(title: "Reader", rows: [
            .section("reading", "Reading"),
            .choice("reading-layout", "Reading mode", $s.readingLayout, ReaderSettings.ReadingLayout.allCases.map { ($0.rawValue, $0.label) }),
            .choice("default-view", "Default view", $s.defaultView, ReaderSettings.DefaultView.allCases.map { ($0.rawValue, $0.label) }),
            .choice("reading-direction", "Reading direction", $s.readingDirection, ReaderSettings.ReadingDirection.allCases.map { ($0.rawValue, $0.label) }),
            .toggle("fit-wide", "Fit wide pages to screen width", $s.fitWideToWidth).disabled(s.defaultView == .horizontal),
            .note("reading-help", "Continuous scroll stacks upright pages vertically. In Pages mode, Horizontal keeps pages upright and Vertical rotates portrait pages. Reading direction controls the horizontal arrow keys."),
            .section("timeline", "Timeline"),
            .toggle("show-timeline", "Show reading timeline", $s.showProgressBar),
            .choice("timeline-style", "Style", $s.timelineStyle, ReaderSettings.TimelineStyle.allCases.map { ($0.rawValue, $0.label) }).disabled(!s.showProgressBar),
            .choice("timeline-scope", "Scope", $s.timelineScope, ReaderSettings.TimelineScope.allCases.map { ($0.rawValue, $0.label) }).disabled(!s.showProgressBar),
            .toggle("chapter-markers", "Show chapter markers", $s.showChapterMarkers).disabled(!s.showProgressBar || s.timelineScope == .chapter),
            .note("timeline-help", "Minimal uses a thin track. Classic uses a larger progress bar. Chapter markers appear on issue and series timelines."),
            .section("history", "Reading history"),
            .value("reading-threshold", "Reading threshold", "30 seconds"),
            .value("progress-threshold", "With progress", "10 seconds · 3 pages"),
            .note("history-help", "Quick previews save your place without appearing in Recently Read. Only time with the app active counts.")
        ])
    }
}
