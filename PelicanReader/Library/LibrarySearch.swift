import Foundation

actor LibrarySearch {
    // The cache keeps a working set of extracted text. Larger libraries and
    // documents still get searched directly from their snapshots.
    private let byteLimit = 8_000_000
    private let entryLimit = 256
    private var cacheDirectory: URL?
    private var cache: [UUID: CachedText] = [:]
    private var cachedBytes = 0

    func matches(_ query: String, in entries: [LibraryArticle], directory: URL,
                 tags: [UUID: Set<LibraryTag>] = [:]) async -> Set<UUID> {
        guard !Task.isCancelled else { return [] }
        let terms = Self.fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return Set(entries.map(\.id)) }
        if cacheDirectory != directory {
            cacheDirectory = directory
            cache.removeAll()
            cachedBytes = 0
        }
        let ids = Set(entries.map(\.id))
        for id in cache.keys where !ids.contains(id) {
            removeCachedText(for: id)
        }

        var results = Set<UUID>()
        for entry in entries {
            guard !Task.isCancelled else { return [] }
            if autoreleasepool(invoking: {
                matches(terms, entry: entry, directory: directory, tags: tags[entry.id] ?? [])
            }) {
                results.insert(entry.id)
            }
        }
        return Task.isCancelled ? [] : results
    }

    private func matches(_ terms: [String], entry: LibraryArticle, directory: URL, tags: Set<LibraryTag>) -> Bool {
        // Newsletter snapshots use an internal placeholder as their URL.
        let urls = entry.newsletterID == nil
            ? [entry.requestedURL, entry.resolvedURL].compactMap { $0?.absoluteString }
            : []
        let labels = [
            entry.title,
            entry.displaySource,
            entry.readingMetadata?.senderAddress,
            entry.readingMetadata?.senderDomain
        ].compactMap { $0 }
        let metadata = Self.fold((labels + tags.map(\.name) + urls + urls.compactMap(\.removingPercentEncoding)).joined(separator: " "))
        let remaining = terms.filter { metadata.range(of: $0, options: .literal) == nil }

        let cached = cache[entry.id]
        if remaining.isEmpty, cached == nil { return true }
        let file = directory.appending(path: entry.id.uuidString).appendingPathExtension("snapshot")
        let version = FileVersion(file)
        if let cached, cached.version != version { removeCachedText(for: entry.id) }
        if remaining.isEmpty { return true }
        guard let version else { return false }

        if let cached = cache[entry.id] {
            return Self.contains(remaining, in: cached.text)
        }
        guard let body = Self.readBody(from: file), !Task.isCancelled else { return false }
        let text = Self.fold(body)
        // Store writes replace files atomically. Confirm that the path still
        // refers to the version that was read before using or retaining text.
        guard !Task.isCancelled, FileVersion(file) == version else { return false }
        let bytes = text.utf8.count
        if cache.count < entryLimit, bytes <= byteLimit - cachedBytes {
            cache[entry.id] = CachedText(version: version, text: text, bytes: bytes)
            cachedBytes += bytes
        }
        return Self.contains(remaining, in: text)
    }

    private func removeCachedText(for id: UUID) {
        if let cached = cache.removeValue(forKey: id) { cachedBytes -= cached.bytes }
    }

    private static func contains(_ terms: [String], in text: String) -> Bool {
        terms.allSatisfy { !Task.isCancelled && text.range(of: $0, options: .literal) != nil }
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static func readBody(from file: URL) -> String? {
        guard let data = try? Data(contentsOf: file),
              !Task.isCancelled,
              let snapshot = try? PropertyListDecoder().decode(SnapshotContent.self, from: data),
              !Task.isCancelled else { return nil }
        switch snapshot.format {
        case .html:
            return NewsletterOfflineImages.readableText(in: snapshot.data)
        case .webArchive:
            guard let archive = (try? PropertyListSerialization.propertyList(from: snapshot.data, format: nil))
                    as? [String: Any],
                  let main = archive["WebMainResource"] as? [String: Any],
                  let html = main["WebResourceData"] as? Data,
                  let mimeType = main["WebResourceMIMEType"] as? String,
                  ["text/html", "application/xhtml+xml"].contains(mimeType.lowercased())
            else { return nil }
            let encoding = main["WebResourceTextEncodingName"] as? String
            return NewsletterOfflineImages.readableText(in: html, encoding: encoding ?? "UTF-8")
        }
    }

    // Decode only the fields search needs from the stored PageSnapshot.
    private struct SnapshotContent: Decodable {
        let data: Data
        let format: PageSnapshot.Format
    }

    private struct FileVersion: Equatable {
        let size: NSNumber
        let inode: NSNumber
        let modified: Date

        init?(_ file: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false)),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? NSNumber,
                  let inode = attributes[.systemFileNumber] as? NSNumber,
                  let modified = attributes[.modificationDate] as? Date else { return nil }
            self.size = size
            self.inode = inode
            self.modified = modified
        }
    }

    private struct CachedText {
        let version: FileVersion
        let text: String
        let bytes: Int
    }
}
