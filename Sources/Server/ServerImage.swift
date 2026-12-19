import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Encodes downsized JPEGs for server page and cover responses.
enum ServerImage {
    /// Downsized, EXIF-upright JPEG data for an image file, or nil if it can't be decoded.
    static func jpegData(from url: URL, maxPixel: Int) -> Data? {
        guard let cg = ImageLoader.decodeDisplay(url, maxPixel: maxPixel)?.cgImage else { return nil }
        return jpeg(cg)
    }

    static func jpeg(_ cg: CGImage, quality: CGFloat = 0.85) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
