import Foundation

struct LibraryFilters {
    enum Read: String, CaseIterable { case all = "All", unread = "Unread", read = "Read" }
    enum Age: String, CaseIterable {
        case all = "All time", week = "Last 7 days", month = "Last 30 days", older = "Older than 30 days"

        func contains(_ date: Date, now: Date, calendar: Calendar) -> Bool {
            let days = self == .week ? 7 : 30
            guard self != .all, let cutoff = calendar.date(byAdding: .day, value: -days, to: now) else { return true }
            return self == .older ? date < cutoff : date >= cutoff
        }
    }
    struct Item {
        let source: String
        let isRead: Bool
        let date: Date
        var isFavorite: Bool = false
    }
    struct SourceCount: Identifiable {
        let source: String
        let count: Int
        var id: String { source }
    }
    var read: Read = .all
    var age: Age = .all
    var sources: Set<String> = []
    var favoritesOnly = false

    var isActive: Bool { read != .all || age != .all || !sources.isEmpty || favoritesOnly }

    func matches(_ item: Item, ignoringRead: Bool = false, ignoringAge: Bool = false,
                 ignoringSources: Bool = false, ignoringFavorites: Bool = false, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        (ignoringRead || read == .all || (read == .read) == item.isRead) &&
        (ignoringAge || age.contains(item.date, now: now, calendar: calendar)) &&
        (ignoringSources || sources.isEmpty || sources.contains(item.source)) &&
        (ignoringFavorites || !favoritesOnly || item.isFavorite)
    }

    func favoriteCount(_ items: [Item], now: Date = Date()) -> Int {
        items.filter { $0.isFavorite && matches($0, ignoringFavorites: true, now: now) }.count
    }

    func sourceCounts(_ items: [Item], now: Date = Date()) -> [SourceCount] {
        let counts = Dictionary(grouping: items.filter { matches($0, ignoringSources: true, now: now) }, by: \.source).mapValues(\.count)
        return Set(counts.keys).union(sources).map { SourceCount(source: $0, count: counts[$0, default: 0]) }
            .sorted { $0.count == $1.count ? $0.source.localizedStandardCompare($1.source) == .orderedAscending : $0.count > $1.count }
    }
    func readCount(_ value: Read, items: [Item], now: Date = Date()) -> Int {
        var filter = self; filter.read = value
        return items.filter { filter.matches($0, now: now) }.count
    }
    func ageCount(_ value: Age, items: [Item], now: Date = Date()) -> Int {
        var filter = self; filter.age = value
        return items.filter { filter.matches($0, now: now) }.count
    }
}

extension LibraryArticle {
    var filterItem: LibraryFilters.Item { .init(source: displaySource, isRead: isRead, date: displayDate, isFavorite: isFavorite) }
}
