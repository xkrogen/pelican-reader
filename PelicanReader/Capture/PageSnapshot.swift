import Foundation

struct PageSnapshot: Codable, Equatable, Sendable {
    enum Format: String, Codable, Sendable {
        case webArchive
        case html
    }

    let data: Data
    let originalURL: URL
    let title: String
    let format: Format
    let readingMetadata: PageReadingMetadata?
    let interactive: OfflinePageBundle?
    var mediaRemoved: Bool?

    init(data: Data, originalURL: URL, title: String, format: Format,
         interactive: OfflinePageBundle? = nil, readingMetadata: PageReadingMetadata? = nil) {
        self.data = data
        self.originalURL = originalURL
        self.title = title
        self.format = format
        self.readingMetadata = readingMetadata
        self.interactive = interactive
    }
}
