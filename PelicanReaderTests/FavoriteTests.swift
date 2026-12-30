import XCTest
@testable import PelicanReader

final class FavoriteTests: XCTestCase {
    @MainActor
    func testFavoritesPersistForLinksAndNewslettersAndBackups() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func store(_ name: String) throws -> LibraryStore {
            try LibraryStore(metadataDirectory: root.appending(path: name).appending(path: "metadata"),
                             snapshotDirectory: root.appending(path: name).appending(path: "snapshots"))
        }
        let library = try store("original")
        let url = try XCTUnwrap(URL(string: "https://example.com/article"))
        let link = try library.saveLink(url)
        try library.saveNewsletter(sourceID: "mail", snapshot: PageSnapshot(data: Data("mail".utf8), originalURL: url, title: "Mail", format: .html))
        let mail = try XCTUnwrap(library.articles.first(where: { $0.newsletterID != nil }))
        XCTAssertTrue(library.articles.allSatisfy { !$0.isFavorite })
        try library.toggleFavorite(link)
        try library.toggleFavorite(mail.id)
        try library.toggleArchive(mail.id)
        try library.moveToSaved(mail.id)
        let reopened = try store("original")
        XCTAssertTrue(reopened.articles.allSatisfy(\.isFavorite))
        let restored = try store("restored")
        try restored.restoreBackup(reopened.exportBackup())
        XCTAssertTrue(restored.articles.allSatisfy(\.isFavorite))
        try restored.toggleFavorite(link)
        XCTAssertFalse(try XCTUnwrap(restored.articles.first(where: { $0.id == link })).isFavorite)
        XCTAssertTrue(try XCTUnwrap(restored.articles.first(where: { $0.id == mail.id })).isFavorite)
    }

    func testFavoriteFacetAndActiveFilters() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let items: [LibraryFilters.Item] = [
            .init(source: "A", isRead: false, date: now, isFavorite: true),
            .init(source: "A", isRead: false, date: now),
            .init(source: "A", isRead: true, date: now, isFavorite: true),
            .init(source: "B", isRead: false, date: now, isFavorite: true),
            .init(source: "A", isRead: false, date: now.addingTimeInterval(-40 * 86400), isFavorite: true)
        ]
        var filters = LibraryFilters()
        XCTAssertFalse(filters.isActive)
        filters.read = .unread
        XCTAssertTrue(filters.isActive)
        filters.read = .all
        filters.age = .week
        XCTAssertTrue(filters.isActive)
        filters.age = .all
        filters.sources = ["A"]
        XCTAssertTrue(filters.isActive)
        filters.sources = []
        filters.favoritesOnly = true
        XCTAssertTrue(filters.isActive)
        XCTAssertEqual(items.filter { filters.matches($0, now: now) }.count, 4)
        filters.read = .unread
        filters.age = .week
        filters.sources = ["A"]
        XCTAssertEqual(filters.favoriteCount(items, now: now), 1)
        XCTAssertEqual(filters.readCount(.read, items: items, now: now), 1)
        XCTAssertEqual(filters.sourceCounts(items, now: now).map(\.count), [1, 1])
        filters.favoritesOnly = false
        XCTAssertEqual(filters.favoriteCount(items, now: now), 1)
        XCTAssertEqual(items.filter { filters.matches($0, now: now) }.count, 2)
    }
}
