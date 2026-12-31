import XCTest
@testable import PelicanReader

final class LibraryFiltersTests: XCTestCase {
    func testTagCountsHonorOtherFacetsAndKeepSelectedTagsVisible() throws {
        let now = Date()
        let notes = try XCTUnwrap(LibraryTag("Notes"))
        let science = try XCTUnwrap(LibraryTag("Science"))
        let other = try XCTUnwrap(LibraryTag("Other"))
        let items: [LibraryFilters.Item] = [
            .init(source: "A", isRead: false, date: now, tags: [notes, science]),
            .init(source: "A", isRead: false, date: now, tags: [notes]),
            .init(source: "B", isRead: false, date: now, tags: [science]),
            .init(source: "A", isRead: true, date: now, tags: [other])
        ]
        var filters = LibraryFilters()
        filters.read = .unread
        filters.sources = ["A"]
        filters.tags = [science, other]
        let counts = filters.tagCounts(items, now: now)
        XCTAssertEqual(counts.map(\.tag), [notes, science, other])
        XCTAssertEqual(counts.map(\.count), [2, 1, 0])
        XCTAssertEqual(items.filter { filters.matches($0, now: now) }.count, 1)
        XCTAssertEqual(filters.sourceCounts(items, now: now).map(\.count), [1, 1])
    }

    func testFacetCountsRespectOtherSelectionsAndRetainSelectedSources() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let items: [LibraryFilters.Item] = [
            .init(source: "B", isRead: false, date: now),
            .init(source: "B", isRead: false, date: now),
            .init(source: "A", isRead: false, date: now),
            .init(source: "A", isRead: true, date: now.addingTimeInterval(-40 * 86400))
        ]
        var filters = LibraryFilters()
        filters.read = .unread
        filters.sources = ["A", "Missing"]
        let counts = filters.sourceCounts(items, now: now)
        XCTAssertEqual(counts.map(\.source), ["B", "A", "Missing"])
        XCTAssertEqual(counts.map(\.count), [2, 1, 0])
        XCTAssertEqual(filters.readCount(.read, items: items, now: now), 1)
        XCTAssertEqual(filters.ageCount(.older, items: items, now: now), 0)
        filters.read = .all
        XCTAssertEqual(filters.ageCount(.older, items: items, now: now), 1)
    }

    func testSourceCountsRerankWhenReadOrAgeChanges() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let old = now.addingTimeInterval(-40 * 86400)
        let items: [LibraryFilters.Item] = [
            .init(source: "A", isRead: false, date: old),
            .init(source: "A", isRead: false, date: old),
            .init(source: "B", isRead: true, date: now),
            .init(source: "B", isRead: true, date: now),
            .init(source: "B", isRead: true, date: now)
        ]
        var filters = LibraryFilters()
        XCTAssertEqual(filters.sourceCounts(items, now: now).map(\.source), ["B", "A"])
        filters.read = .unread
        XCTAssertEqual(filters.sourceCounts(items, now: now).map(\.source), ["A"])
        filters.read = .all
        filters.age = .week
        XCTAssertEqual(filters.sourceCounts(items, now: now).map(\.source), ["B"])
        filters.age = .older
        XCTAssertEqual(filters.sourceCounts(items, now: now).map(\.count), [2])
    }

    func testAgeBoundariesAndOverlappingPresets() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let seven = calendar.date(byAdding: .day, value: -7, to: now)!
        let thirty = calendar.date(byAdding: .day, value: -30, to: now)!
        XCTAssertTrue(LibraryFilters.Age.week.contains(seven, now: now, calendar: calendar))
        XCTAssertTrue(LibraryFilters.Age.month.contains(seven, now: now, calendar: calendar))
        XCTAssertTrue(LibraryFilters.Age.month.contains(thirty, now: now, calendar: calendar))
        XCTAssertFalse(LibraryFilters.Age.older.contains(thirty, now: now, calendar: calendar))
        XCTAssertTrue(LibraryFilters.Age.older.contains(thirty.addingTimeInterval(-1), now: now, calendar: calendar))
    }
}
