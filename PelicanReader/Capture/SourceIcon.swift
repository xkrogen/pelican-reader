import Foundation
import ImageIO
import UniformTypeIdentifiers

enum SourceIcon {
    // SourceBadge renders the favicon in a 28-point square on displays up to 3×.
    static let faviconPixelSize = 84

    static func normalized(_ data: Data) -> Data? {
        guard let source = imageSource(data), dimensions(of: source, at: 0) != nil else { return nil }
        return thumbnail(of: source, at: 0, maximumPixelSize: 64)
    }

    static func normalizedFavicon(_ data: Data) -> Data? {
        guard let source = imageSource(data) else { return nil }
        // ICO frames are size variants. Other multi-frame formats can contain animations or pages.
        let count = CGImageSourceGetType(source) == UTType.ico.identifier as CFString
            ? CGImageSourceGetCount(source) : 1
        guard count <= 256 else { return nil }
        let frames = (0..<count).compactMap { index -> (index: Int, resolution: Int)? in
            guard let size = dimensions(of: source, at: index), size.long <= size.short * 2 else { return nil }
            return (index, size.long)
        }.sorted { $0.resolution > $1.resolution }
        for frame in frames {
            if let icon = thumbnail(of: source, at: frame.index, maximumPixelSize: faviconPixelSize) { return icon }
        }
        return nil
    }

    static func faviconResolution(_ data: Data) -> Int {
        guard let source = imageSource(data), let size = dimensions(of: source, at: 0),
              size.long <= size.short * 2 else { return 0 }
        return size.long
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

    private static func thumbnail(of source: CGImageSource, at index: Int, maximumPixelSize: Int) -> Data? {
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize
              ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    static func fetch(_ urls: [URL], download: @escaping NewsletterOfflineImages.Download = NewsletterImageRequest.download) async -> Data? {
        await withTaskGroup(of: Data?.self) { group in
            group.addTask {
                for url in urls.prefix(3) {
                    guard !Task.isCancelled else { return nil }
                    if let data = await download(url)?.data, let icon = normalized(data) { return icon }
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(3))
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
    }
}
