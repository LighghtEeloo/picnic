import Foundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// Coordinates always refer to the displayed, upright pixels, origin at top left.
/// The preview is aspect-fit; letterboxing is outside the gesture surface.
public enum Frame {
    private static let renderer = CIContext(options: [.cacheIntermediates: false])

    public static func load(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096
        ] as CFDictionary)
    }

    public static func rotate(_ image: CGImage, turns: Int) -> CGImage {
        let direction: CGImagePropertyOrientation = [.up, .right, .down, .left][turns % 4]
        guard direction != .up else { return image }
        let rotated = CIImage(cgImage: image).oriented(direction)
        return renderer.createCGImage(rotated, from: rotated.extent) ?? image
    }

    public static let full = CGRect(x: 0, y: 0, width: 1, height: 1)

    public static func crop(_ image: CGImage, to selection: CGRect) -> CGImage? {
        let rect = selection.intersection(full)
        guard !rect.isEmpty else { return nil }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let x = ceil(rect.minX * w), y = ceil(rect.minY * h)
        let width = floor(rect.maxX * w) - x, height = floor(rect.maxY * h) - y
        guard width > 0, height > 0 else { return nil }
        return image.cropping(to: CGRect(x: x, y: y, width: width, height: height))
    }

    /// Fresh raster strips source metadata, thumbnails and any hidden pixels under alpha.
    public static func png(_ image: CGImage) -> Data? {
        guard let bitmap = CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(bounds)
        bitmap.draw(image, in: bounds)
        let data = NSMutableData()
        guard let raster = bitmap.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, raster, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
