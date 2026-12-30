import Foundation
import ImageIO
import os

/// Compare the act of displaying a preview, keeping downloads and decoding
/// identical in both arms. Balance pairs separately for normal and fast turns.
struct PreviewComparison {
    static let enabled = ProcessInfo.processInfo.arguments.contains("--compare-previews")
    private var next: [Bool: Bool] = [:]

    mutating func allowPreview(rapid: Bool) -> Bool {
        if let paired = next.removeValue(forKey: rapid) { return paired }
        let first = Bool.random()
        next[rapid] = !first
        return first
    }
}

/// Schedule only the optional preview. The full decode never waits on this timer.
@MainActor
final class PreviewGate {
    private let deadline: UInt64
    private var pending: Task<Void, Never>?
    private var finished = false
    private(set) var shown = false

    init(start: UInt64, rapid: Bool = false) {
        deadline = start + (rapid ? 0 : 50_000_000)
    }

    func offer(_ display: @escaping @MainActor () -> Bool) {
        guard !finished, !shown, pending == nil else { return }
        let now = ReaderPerformance.now()
        guard now < deadline else { shown = display(); return }
        let delay = deadline - now
        pending = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: delay) } catch { return }
            guard let self, !self.finished else { return }
            self.shown = display()
        }
    }

    func finish() {
        finished = true
        pending?.cancel()
        pending = nil
    }
}

struct PageArmMetrics: Sendable {
    var started = 0, visible = 0, full = 0, under50 = 0, previews = 0
    var visibleMS = 0.0, fullMS = 0.0
    mutating func first(_ ms: Double, preview: Bool) {
        visible += 1
        visibleMS += ms
        if ms < 50 { under50 += 1 }
        if preview { previews += 1 }
    }
    mutating func ready(_ ms: Double) {
        full += 1
        fullMS += ms
    }
    static let columns = ["started", "visible", "visible_total_ms", "under_50ms", "previews", "full", "full_total_ms"]
    var values: [Int] { [started, visible, Int(visibleMS), under50, previews, full, Int(fullMS)] }
}

/// Process totals, sampled by the existing opt-in memory recorder. No page identifiers.
struct OnlinePageMetrics: Sendable {
    static let comparisonColumns = ["adaptive", "no_preview"].flatMap { arm in
        PageArmMetrics.columns.map { arm + "_" + $0 }
    }
    var arms = [PageArmMetrics(), PageArmMetrics()]
    var full = 0, fullMS = 0.0
    mutating func recordFull(_ ms: Double, arm: Int?, hadPreview: Bool) {
        full += 1
        fullMS += ms
        if let arm {
            arms[arm].ready(ms)
            if !hadPreview { arms[arm].first(ms, preview: false) }
        }
        if !hadPreview { recordVisible(ms) }
    }
    static let totals = OSAllocatedUnfairLock(initialState: OnlinePageMetrics())
    var fullHits = 0, preparedHits = 0, waiting = 0, cold = 0
    var scans = 0, previews = 0, visible = 0
    var visibleMS = 0.0
    var diskHits = 0, under50 = 0, over500 = 0, slowest = 0
    mutating func recordVisible(_ milliseconds: Double) {
        visible += 1
        visibleMS += milliseconds
        if milliseconds < 50 { under50 += 1 }
        if milliseconds >= 500 { over500 += 1 }
        slowest = max(slowest, Int(milliseconds))
    }
    var values: [Int] {
        [fullHits, preparedHits, waiting, cold, scans, previews, visible, Int(visibleMS),
         diskHits, under50, over500, slowest, full, Int(fullMS)] + arms.flatMap { $0.values }
    }
}

typealias PagePreviewHandler = @MainActor @Sendable (DisplayImage) -> Void

/// Find a complete first DC scan in a progressive JPEG. Unlike a truncated
/// baseline JPEG this contains information for every row. Skip variable-length
/// metadata (including nested JPEG thumbnails) and inspect each scan byte once.
struct PagePreview {
    private var offset = 2
    private var progressive = false
    private var inScan = false
    private(set) var finished = false
    static let limit = 512 * 1024

    mutating func decode(_ data: Data, maxPixel: Int) -> DisplayImage? {
        guard !finished, data.count >= 4 else { return nil }
        let end = data.withUnsafeBytes { raw -> Int? in
            let b = raw.bindMemory(to: UInt8.self)
            guard b[0] == 255, b[1] == 216 else { finished = true; return nil }
            let n = min(b.count, Self.limit)
            while offset + 1 < n {
                if b[offset] != 255 {
                    guard inScan else { finished = true; return nil }
                    offset += 1
                    continue
                }
                let marker = b[offset+1]
                if marker == 255 { offset += 1; continue }
                if inScan {
                    if marker == 0 || (208...215).contains(marker) { offset += 2; continue }
                    finished = true
                    return marker == 217 ? nil : offset
                }
                if marker == 192 || marker == 193 || marker == 217 {
                    finished = true
                    return nil
                }
                guard offset + 3 < n else { return nil }
                let length = Int(b[offset+2]) * 256 + Int(b[offset+3])
                guard length >= 2 else { finished = true; return nil }
                if marker == 194 { progressive = true }
                if marker == 218 {
                    guard progressive else { finished = true; return nil }
                    inScan = true
                }
                offset += length + 2
            }
            return nil
        }
        if data.count >= Self.limit { finished = true }
        guard let end else { return nil }
        // Terminate a private copy at the scan boundary. Never change the original.
        var scan = Data(data.prefix(end))
        scan.append(contentsOf: [0xff, 0xd9])
        return ImageLoader.decodeDisplay(data: scan, maxPixel: min(maxPixel, 768))
    }
}
