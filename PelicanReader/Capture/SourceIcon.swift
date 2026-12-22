import Foundation
import ImageIO
import UniformTypeIdentifiers

enum SourceIcon {
    // SourceBadge renders the favicon in a 28-point square on displays up to 3×.
    static let faviconPixelSize = 84

    struct Favicon: Sendable {
        let data: Data
        let resolution: Int
        let hasTransparentBackground: Bool

        // Favor a transparent glyph once it can fill the badge at native 1× size.
        var rank: Int {
            let transparentGlyph = hasTransparentBackground && resolution >= faviconPixelSize / 3
            return resolution + (transparentGlyph ? faviconPixelSize : 0)
        }
        var isIdeal: Bool { resolution == faviconPixelSize && hasTransparentBackground }
    }

    static func normalizedFavicon(_ data: Data) -> Favicon? {
        guard let source = imageSource(data) else { return nil }
        // ICO frames are size variants. Other multi-frame formats can contain animations or pages.
        let count = CGImageSourceGetType(source) == UTType.ico.identifier as CFString
            ? CGImageSourceGetCount(source) : 1
        guard count <= 256 else { return nil }
        let frames = (0..<count).compactMap { index -> (index: Int, resolution: Int)? in
            guard let size = dimensions(of: source, at: index), size.long <= size.short * 2 else { return nil }
            return (index, size.short)
        }.sorted { $0.resolution > $1.resolution }
        for frame in frames {
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, frame.index, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: faviconPixelSize
            ] as CFDictionary), let png = pngData(for: image) else { continue }
            return favicon(png, image: image)
        }
        return nil
    }

    static func cachedFavicon(_ data: Data) -> Favicon? {
        guard let source = imageSource(data), let size = dimensions(of: source, at: 0),
              size.long <= faviconPixelSize, size.long <= size.short * 2,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return favicon(data, image: image)
    }

    private static func favicon(_ data: Data, image: CGImage) -> Favicon {
        Favicon(data: data, resolution: min(image.width, image.height),
                hasTransparentBackground: hasTransparentBackground(image))
    }

    private static func hasTransparentBackground(_ image: CGImage) -> Bool {
        guard [.first, .last, .premultipliedFirst, .premultipliedLast].contains(image.alphaInfo) else { return false }
        let side = 16
        let stride = side * 4
        guard let bitmap = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                     bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                        | CGBitmapInfo.byteOrder32Big.rawValue),
              let pixels = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        bitmap.setBlendMode(.copy)
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        func isClear(_ pixel: Int) -> Bool { pixels[pixel * 4 + 3] < 32 }
        let corners = [0, side - 1, side * (side - 1), side * side - 1]
        // Rounded corners alone do not make an opaque tile a transparent glyph.
        return corners.allSatisfy(isClear) && (0..<side * side).filter(isClear).count >= side * side / 5
    }

    private static func imageSource(_ data: Data) -> CGImageSource? {
        guard data.count <= 5_000_000 else { return nil }
        return CGImageSourceCreateWithData(data as CFData, nil)
    }

    private static func dimensions(of source: CGImageSource, at index: Int) -> (short: Int, long: Int)? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (2...8192).contains(width), (2...8192).contains(height), width * height <= 25_000_000 else { return nil }
        return (min(width, height), max(width, height))
    }

    private static func pngData(for image: CGImage) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    static func fetch(_ urls: [URL], download: @escaping NewsletterOfflineImages.Download = NewsletterImageRequest.download) async -> Data? {
        let deadline = ContinuousClock.now + .seconds(3)
        var best: Favicon?
        for url in urls {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { break }
            guard let data = await before(deadline, { await download(url)?.data }), !Task.isCancelled,
                  let icon = normalizedFavicon(data), icon.rank > (best?.rank ?? 0) else { continue }
            if icon.isIdeal { return icon.data }
            best = icon
        }
        return Task.isCancelled ? nil : best?.data
    }

    static func before<T: Sendable>(
        _ deadline: ContinuousClock.Instant, _ request: @escaping @Sendable () async -> T?
    ) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await request() }
            group.addTask {
                try? await Task.sleep(until: deadline, clock: .continuous)
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
    }
}
