import SwiftUI
import Observation

enum ReaderFitMode: String, CaseIterable {
    case fit, width, height, actual

    var label: String {
        switch self {
        case .fit: return "Fit page"
        case .width: return "Fit width"
        case .height: return "Fit height"
        case .actual: return "Actual size"
        }
    }
}

/// Geometry uses the displayed orientation. No decoded bitmap is retained here.
@MainActor
struct ReaderPageGeometry {
    let container: CGSize
    let fitted: CGSize
    let nativeWidth: CGFloat
    let preferWidth: Bool

    init(pixels: CGSize, portrait: Bool, rotate: Bool, fitWide: Bool, container: CGSize) {
        self.container = container
        let spin = rotate && portrait
        let width = spin ? pixels.height : pixels.width
        let height = spin ? pixels.width : pixels.height
        nativeWidth = width
        fitted = RotatingImageView.fit(aspect: height > 0 ? width / height : 0, in: container)
        preferWidth = rotate && !portrait && fitWide
    }

    init(model: AppModel, settings: ReaderSettings, container: CGSize) {
        let image = model.current
        self.init(pixels: image?.pixelSize ?? .zero, portrait: image?.isPortrait ?? false,
                  rotate: model.readingPortrait, fitWide: settings.fitWideToWidth, container: container)
    }

    var maximumZoom: CGFloat {
        guard fitted.width > 0 else { return 8 }
        return min(8, max(2.5, nativeWidth / fitted.width * 1.25))
    }

    func baseline(_ mode: ReaderFitMode) -> (zoom: CGFloat, pan: CGSize) {
        guard fitted.width > 0, fitted.height > 0 else { return (1, .zero) }
        let effective: ReaderFitMode = mode == .fit && preferWidth ? .width : mode
        let factor: CGFloat
        switch effective {
        case .fit: factor = 1
        case .width: factor = container.width / fitted.width
        case .height: factor = container.height / fitted.height
        case .actual: factor = nativeWidth / fitted.width
        }
        let zoom = min(max(factor, 1), maximumZoom)
        let top = effective == .width ? max(0, (zoom * fitted.height - container.height) / 2) : 0
        return (zoom, clamped(CGSize(width: 0, height: top), zoom: zoom))
    }

    func clamped(_ offset: CGSize, zoom: CGFloat) -> CGSize {
        guard zoom > 1, fitted.width > 0, fitted.height > 0 else { return .zero }
        let x = max(0, (zoom * fitted.width - container.width) / 2)
        let y = max(0, (zoom * fitted.height - container.height) / 2)
        return CGSize(width: min(max(offset.width, -x), x), height: min(max(offset.height, -y), y))
    }

    func anchoredPan(target: CGFloat, fromZoom: CGFloat, fromPan: CGSize, anchor: CGPoint) -> CGSize {
        guard fromZoom > 0 else { return fromPan }
        let x = anchor.x - container.width / 2
        let y = anchor.y - container.height / 2
        let ratio = target / fromZoom
        return clamped(CGSize(width: x - ratio * (x - fromPan.width),
                              height: y - ratio * (y - fromPan.height)), zoom: target)
    }
}

/// One transform per reader. Keyboard, context menu and trackpad share these commands.
@MainActor @Observable
final class ReaderViewport {
    private(set) var zoom: CGFloat = 1
    private(set) var pan: CGSize = .zero
    private(set) var fitMode: ReaderFitMode = .fit
    private(set) var containerSize: CGSize = .zero

    func resize(_ geometry: ReaderPageGeometry) {
        containerSize = geometry.container
        fit(in: geometry, animated: false)
    }

    func fit(_ mode: ReaderFitMode? = nil, in geometry: ReaderPageGeometry, animated: Bool = true) {
        if let mode { fitMode = mode }
        guard geometry.fitted.width > 0, geometry.fitted.height > 0 else { return }
        let target = geometry.baseline(fitMode)
        withAnimation(animated ? .spring(response: 0.3, dampingFraction: 0.85) : nil) {
            zoom = target.zoom
            pan = target.pan
        }
    }

    func cycleFit(in geometry: ReaderPageGeometry) -> String {
        if geometry.fitted.width > 0, zoom > geometry.baseline(fitMode).zoom + 0.01 {
            fit(in: geometry)
            return "Fit to screen"
        }
        let modes = ReaderFitMode.allCases
        let current = modes.firstIndex(of: fitMode) ?? 0
        fit(modes[(current + 1) % modes.count], in: geometry)
        return fitMode.label
    }

    func zoomBy(_ factor: CGFloat, in geometry: ReaderPageGeometry) {
        guard geometry.container.width > 0, geometry.container.height > 0 else { return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            zoom = min(max(zoom * factor, 1), geometry.maximumZoom)
            pan = geometry.clamped(pan, zoom: zoom)
        }
    }

    func magnify(from start: CGFloat, offset: CGSize, scale: CGFloat, anchor: CGPoint,
                 in geometry: ReaderPageGeometry) {
        zoom = min(max(start * scale, 1), geometry.maximumZoom)
        pan = geometry.anchoredPan(target: zoom, fromZoom: start, fromPan: offset, anchor: anchor)
    }

    func smartZoom(at point: CGPoint, in geometry: ReaderPageGeometry) {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
            if zoom > 1 {
                zoom = 1
                pan = .zero
            } else {
                magnify(from: 1, offset: .zero, scale: 2.5, anchor: point, in: geometry)
            }
        }
    }

    func offset(by delta: CGSize, in geometry: ReaderPageGeometry) -> CGSize {
        let proposed = CGSize(width: pan.width + delta.width, height: pan.height + delta.height)
        return geometry.clamped(proposed, zoom: min(zoom, geometry.maximumZoom))
    }

    func move(by delta: CGSize, in geometry: ReaderPageGeometry) {
        pan = offset(by: delta, in: geometry)
    }

    /// Return false at the edge so the keyboard command can turn the page.
    func panBy(dx: CGFloat, dy: CGFloat, in geometry: ReaderPageGeometry) -> Bool {
        guard zoom > 1 else { return false }
        let step = CGSize(width: dx * geometry.container.width * 0.18, height: dy * geometry.container.height * 0.18)
        let target = offset(by: step, in: geometry)
        guard abs(target.width - pan.width) > 0.5 || abs(target.height - pan.height) > 0.5 else { return false }
        withAnimation(.easeOut(duration: 0.12)) { pan = target }
        return true
    }
}
