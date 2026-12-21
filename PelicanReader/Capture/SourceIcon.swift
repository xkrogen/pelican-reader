import Foundation
import ImageIO
import UniformTypeIdentifiers

enum SourceIcon {
    static func normalized(_ data: Data) -> Data? {
        normalized(data, maximumAspectRatio: nil)
    }

    static func normalizedFavicon(_ data: Data) -> Data? {
        normalized(data, maximumAspectRatio: 2)
    }

    private static func normalized(_ data: Data, maximumAspectRatio: Int?) -> Data? {
        guard data.count <= 5_000_000,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (2...8192).contains(width), (2...8192).contains(height), width * height <= 25_000_000,
              maximumAspectRatio.map({ max(width, height) <= min(width, height) * $0 }) ?? true,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 64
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
