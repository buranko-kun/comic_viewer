import CoreGraphics
import Foundation
import os

/// A decoded, EXIF-upright image ready to display. `cgImage` is already rotated to
/// its visual orientation (decoded with kCGImageSourceCreateThumbnailWithTransform),
/// so `isPortrait` is simply height > width of that bitmap.
struct DisplayImage: Identifiable {
    // Value copies share this token. Counters never retain images or file identities.
    final class Lifetime: Sendable {
        private static let totals = OSAllocatedUnfairLock(initialState: (count: 0, bytes: 0))
        private let bytes: Int
        static var snapshot: (count: Int, bytes: Int) { totals.withLock { $0 } }
        init(bytes: Int) {
            self.bytes = bytes
            Self.totals.withLock { $0.count += 1; $0.bytes += bytes }
        }
        deinit {
            Self.totals.withLock { $0.count -= 1; $0.bytes -= bytes }
        }
    }
    let lifetime: Lifetime
    init(cgImage: CGImage, isPortrait: Bool) {
        self.cgImage = cgImage
        self.isPortrait = isPortrait
        lifetime = Lifetime(bytes: cgImage.bytesPerRow * cgImage.height)
    }
    let id = UUID()
    let cgImage: CGImage
    let isPortrait: Bool
    var pixelSize: CGSize { CGSize(width: cgImage.width, height: cgImage.height) }
}
