import XCTest
@testable import PelicanReader

final class PublisherLoginTests: XCTestCase {
    func testPublisherInputUsesCanonicalOriginAndDomainIdentity() throws {
        let login = try XCTUnwrap(PublisherLogin(input: "  HTTPS://WWW.Example.com/article?q=1  "))
        XCTAssertEqual(login.url.absoluteString, "https://www.example.com/")
        XCTAssertEqual(login.name, "example.com")
        XCTAssertEqual(login.id, PublisherLogin(input: "example.com")?.id)
        XCTAssertNil(PublisherLogin(input: "file:///tmp/test"))
        XCTAssertNil(PublisherLogin(input: "https://user:password@example.com"))
        XCTAssertNil(PublisherLogin(input: "not a domain"))
        XCTAssertNil(PublisherLogin(input: "localhost"))
    }

    func testPublisherSurvivesIdentityProviderNavigation() throws {
        var selection = PublisherLoginSelection()
        selection.observe(URL(string: "https://news.example.com/article"))
        let identityProvider = try XCTUnwrap(URL(string: "https://accounts.example.net/login"))
        selection.observe(identityProvider)
        XCTAssertEqual(selection.publisher?.id, "news.example.com")
        XCTAssertEqual(selection.publisher?.url.absoluteString, "https://news.example.com/")
    }

    func testNoUsableNavigationRequiresPublisherAndFallbackOpensIt() throws {
        var selection = PublisherLoginSelection()
        selection.observe(URL(string: "about:blank"))
        selection.observe(URL(string: "http://localhost/"))
        XCTAssertNil(selection.publisher)
        XCTAssertNil(selection.choose("invalid domain"))
        XCTAssertNil(selection.publisher)
        let destination = try XCTUnwrap(selection.choose("www.publisher.example"))
        XCTAssertEqual(destination.absoluteString, "https://www.publisher.example/")
        XCTAssertEqual(selection.publisher?.id, "publisher.example")
        selection.observe(URL(string: "https://identity.example/login"))
        XCTAssertEqual(selection.publisher?.id, "publisher.example")
    }

    @MainActor
    func testPublisherDetailsAreLoadedOnceForLegacyAndNewLogins() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func open() throws -> LibraryStore {
            try LibraryStore(metadataDirectory: root.appending(path: "metadata"),
                             snapshotDirectory: root.appending(path: "snapshots"))
        }
        let legacy = try JSONDecoder().decode(PublisherLogin.self, from: Data(#"{"url":"https://example.com/"}"#.utf8))
        let initial = try open()
        try initial.rememberPublisher(legacy)
        let store = try open()
        try await store.cachePublisherMetadata { _ in nil }
        XCTAssertNil(store.publisherLogins.first?.metadata)

        let details = PublisherLogin.Metadata(title: "Daily News", icon: Data([1, 2, 3]))
        try await store.cachePublisherMetadata { login in
            XCTAssertEqual(login, legacy)
            return details
        }
        let reopened = try open()
        try reopened.rememberPublisher(legacy)
        let other = try XCTUnwrap(PublisherLogin(input: "second.example"))
        try reopened.rememberPublisher(other)
        try await reopened.cachePublisherMetadata { login in
            XCTAssertEqual(login, other)
            return PublisherLogin.Metadata(title: nil, icon: nil)
        }
        let final = try open()
        XCTAssertEqual(final.publisherLogins.first?.metadata, details)
        try await final.cachePublisherMetadata { _ in
            XCTFail("Cached publishers should not trigger another lookup")
            return nil
        }
    }

    @MainActor
    func testRemovalDuringLookupDoesNotRestorePublisher() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(metadataDirectory: root.appending(path: "metadata"),
                                     snapshotDirectory: root.appending(path: "snapshots"))
        try store.rememberPublisher(XCTUnwrap(PublisherLogin(input: "example.com")))
        try await store.cachePublisherMetadata { login in
            try? store.removePublisher(login)
            return PublisherLogin.Metadata(title: "Old site", icon: nil)
        }
        XCTAssertTrue(store.publisherLogins.isEmpty)
    }

    @MainActor
    func testDuplicateDomainIsRememberedOnce() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(metadataDirectory: root.appending(path: "metadata"),
                                     snapshotDirectory: root.appending(path: "snapshots"))
        let first = try XCTUnwrap(PublisherLogin(input: "https://www.example.com/path"))
        let duplicate = try XCTUnwrap(PublisherLogin(input: "example.com"))
        try store.rememberPublisher(first)
        try store.rememberPublisher(duplicate)
        XCTAssertEqual(store.publisherLogins.count, 1)
        XCTAssertEqual(store.publisherLogins.first?.id, "example.com")
        try store.removePublisher(duplicate)
        XCTAssertTrue(store.publisherLogins.isEmpty)
    }
}
