import SwiftUI
import AppKit

struct ReaderOrientedOverlay<Overlay: View>: View {
    let isPortrait: Bool
    @ViewBuilder let content: () -> Overlay

    var body: some View {
        GeometryReader { geo in
            content()
                .frame(
                    width: isPortrait ? geo.size.height : geo.size.width,
                    height: isPortrait ? geo.size.width : geo.size.height
                )
                .rotationEffect(isPortrait ? .degrees(90) : .zero)
                .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}
