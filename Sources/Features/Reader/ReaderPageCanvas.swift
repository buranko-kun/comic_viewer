import SwiftUI

/// The paged renderer owns only gesture-local state. It never holds the previous page.
struct ReaderPageCanvas: View {
    let image: DisplayImage
    let rotate: Bool
    let fitWide: Bool
    let viewport: ReaderViewport

    @GestureState private var dragOffset: CGSize = .zero
    @State private var pinchStart: (zoom: CGFloat, pan: CGSize)?

    var body: some View {
        GeometryReader { proxy in
            let geometry = pageGeometry(proxy.size)
            RotatingImageView(image: image, rotate: rotate, zoomed: viewport.zoom > 1)
                .scaleEffect(min(viewport.zoom, geometry.maximumZoom))
                .offset(viewport.offset(by: dragOffset, in: geometry))
                .frame(width: proxy.size.width, height: proxy.size.height)
                .contentShape(Rectangle())
                .gesture(magnify(in: geometry))
                .simultaneousGesture(drag(in: geometry))
                .simultaneousGesture(SpatialTapGesture(count: 2).onEnded {
                    viewport.smartZoom(at: $0.location, in: geometry)
                })
                .onAppear { viewport.resize(geometry) }
                .onChange(of: proxy.size) { _, size in viewport.resize(pageGeometry(size)) }
        }
    }

    private func pageGeometry(_ size: CGSize) -> ReaderPageGeometry {
        ReaderPageGeometry(pixels: image.pixelSize, portrait: image.isPortrait, rotate: rotate,
                           fitWide: fitWide, container: size)
    }

    private func magnify(in geometry: ReaderPageGeometry) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = pinchStart ?? (zoom: viewport.zoom, pan: viewport.pan)
                if pinchStart == nil { pinchStart = start }
                viewport.magnify(from: start.zoom, offset: start.pan, scale: value.magnification,
                                 anchor: value.startLocation, in: geometry)
            }
            .onEnded { _ in
                viewport.move(by: .zero, in: geometry)
                pinchStart = nil
            }
    }

    private func drag(in geometry: ReaderPageGeometry) -> some Gesture {
        DragGesture()
            .updating($dragOffset) { value, state, _ in
                state = viewport.zoom > 1 ? value.translation : .zero
            }
            .onEnded { value in
                guard viewport.zoom > 1 else { return }
                viewport.move(by: value.translation, in: geometry)
            }
    }
}
