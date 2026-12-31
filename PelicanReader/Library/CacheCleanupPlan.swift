import Foundation

extension LibraryArticle {
    var cacheActivity: Date { max(displayDate, lastOpenedAt ?? .distantPast) }
}

struct CacheCleanupPlan: Sendable {
    struct Entry: Sendable {
        let id: UUID
        let activity: Date
        let totalBytes: Int
        let file: URL
    }

    struct Target: Sendable {
        let entry: Entry
        let revision: Int
        let mediaOnly: Bool
        let bytes: Int
        var id: UUID { entry.id }
    }

    let entries: [Entry]
    let revision: Int
    let mediaSavings: [UUID: Int]

    func targets(olderThan days: Int, mediaOnly: Bool, now: Date = Date()) -> [Target] {
        let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: now) ?? now
        return entries.compactMap { entry in
            guard days == 0 || entry.activity < cutoff else { return nil }
            let bytes = mediaOnly ? mediaSavings[entry.id, default: 0] : entry.totalBytes
            guard bytes > 0 else { return nil }
            return Target(entry: entry, revision: revision, mediaOnly: mediaOnly, bytes: bytes)
        }
    }

    // Decode one snapshot at a time off the main actor. Only counts survive the scan.
    static func scan(_ entries: [Entry], revision: Int) async -> Self {
        var savings: [UUID: Int] = [:]
        for entry in entries {
            if Task.isCancelled { break }
            savings[entry.id] = autoreleasepool { replacement(entry.file)?.savings }
        }
        return Self(entries: entries, revision: revision, mediaSavings: savings)
    }

    static func reducedData(_ url: URL) async -> Data? {
        reducedDataFromFile(url)
    }

    static func reducedDataFromFile(_ url: URL) -> Data? {
        autoreleasepool { replacement(url)?.data }
    }

    static func reducedData(_ snapshot: PageSnapshot, originalSize: Int) throws -> Data? {
        guard snapshot.mediaRemoved != true,
              var smaller = SnapshotMedia.removingMedia(from: snapshot) else { return nil }
        smaller.mediaRemoved = true
        let reduced = try PropertyListEncoder().encode(smaller)
        return reduced.count < originalSize ? reduced : nil
    }

    private static func replacement(_ file: URL) -> (data: Data, savings: Int)? {
        guard let data = try? Data(contentsOf: file),
              let snapshot = try? PropertyListDecoder().decode(PageSnapshot.self, from: data),
              let reduced = try? reducedData(snapshot, originalSize: data.count) else { return nil }
        return (reduced, data.count - reduced.count)
    }
}
