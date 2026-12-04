import AppKit
import ImageIO
import UniformTypeIdentifiers

enum VectorImageAsset {
    private static let cache = NSCache<NSData, NSImage>()
    static let maxBytes = 24_000_000

    static func isPNG(_ data: Data) -> Bool {
        guard data.count >= 24, data.count <= maxBytes,
              data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { return false }
        let dimensions = Array(data[16..<24])
        let width = dimensions.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        let height = dimensions.suffix(4).reduce(0) { ($0 << 8) | Int($1) }
        return (1...4096).contains(width) && (1...4096).contains(height)
    }

    static func image(_ data: Data) -> CGImage? {
        guard isPNG(data) else { return nil }
        let key = data as NSData
        if let cached = cache.object(forKey: key) { return cached.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        cache.totalCostLimit = 96_000_000
        cache.setObject(NSImage(cgImage: image, size: .zero), forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }

    static func normalizedPNG(_ data: Data, maxDimension: Int = 3072) throws -> Data {
        guard data.count <= 40_000_000,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDimension
              ] as CFDictionary) else { throw NadeauError.message("Choose a readable PNG, JPEG, TIFF or HEIC image under 40 MB.") }
        let bytes = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(output, thumbnail, nil)
        guard CGImageDestinationFinalize(output), isPNG(bytes as Data) else { throw CocoaError(.fileWriteUnknown) }
        return bytes as Data
    }
}
