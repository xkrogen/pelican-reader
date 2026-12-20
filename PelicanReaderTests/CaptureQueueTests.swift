import XCTest
@testable import PelicanReader

final class CaptureQueueTests: XCTestCase {
    @MainActor
    func testRefetchPreservesReadableCopyUntilSuccess() async throws {
        let store = try makeStore()
        let article = try save("inlet", in: store)
        let fetch = ControlledFetch()
        let queue = CaptureQueue(fetch: fetch.capture)
        let snapshot = PageSnapshot(data: Data("saved".utf8), originalURL: article.sourceURL,
                                    title: "Saved", format: .webArchive)
        try store.store(snapshot, for: article.id)
        queue.enqueue(article, in: store, replacing: true)
        try await wait { fetch.urls.count == 1 }
        fetch.fail()
        try await wait { queue.states[article.id] == .failed("Synthetic publisher error") }
        XCTAssertEqual(try store.readSnapshot(for: article.id), snapshot)
        queue.enqueue(article, in: store, replacing: true)
        try await wait { fetch.urls.count == 2 }
        fetch.succeed("New copy")
        try await wait { queue.states[article.id] == nil }
        XCTAssertEqual(try store.readSnapshot(for: article.id)?.title, "New copy")
    }

    @MainActor
    func testOfflineSaveWaitsAndRepeatedReconnectDoesNotDuplicateCapture() async throws {
        let store = try makeStore()
        let article = try save("inlet", in: store)
        let fetch = ControlledFetch()
        let queue = CaptureQueue(networkAvailable: false, fetch: fetch.capture)

        queue.enqueue(article, in: store)
        queue.enqueueInbox(in: store)
        await Task.yield()
        XCTAssertEqual(queue.states[article.id], .waitingForConnection)
        XCTAssertTrue(fetch.urls.isEmpty)
        XCTAssertFalse(store.isCached(article.id))

        queue.setNetworkAvailable(true, in: store)
        queue.setNetworkAvailable(true, in: store)
        try await wait { fetch.urls.count == 1 }
        XCTAssertEqual(queue.states[article.id], .fetching)
        fetch.succeed("Saved article")
        try await wait { queue.states[article.id] == nil }
        queue.enqueueInbox(in: store)
        XCTAssertEqual(fetch.urls, [article.sourceURL])
        XCTAssertTrue(store.isCached(article.id))
    }

    @MainActor
    func testConnectionLossRetriesTheActiveRequestWithoutStoringItsLateResult() async throws {
        let store = try makeStore()
        let article = try save("inlet", in: store)
        let fetch = ControlledFetch()
        let queue = CaptureQueue(fetch: fetch.capture)

        queue.enqueue(article, in: store)
        try await wait { fetch.urls.count == 1 }
        queue.setNetworkAvailable(false, in: store)
        queue.setNetworkAvailable(false, in: store)
        XCTAssertEqual(queue.states[article.id], .waitingForConnection)

        queue.setNetworkAvailable(true, in: store)
        queue.enqueue(article, in: store)
        XCTAssertEqual(queue.states[article.id], .queued)
        fetch.succeed("Canceled copy")
        try await wait { fetch.urls.count == 2 }
        XCTAssertFalse(store.isCached(article.id))
        XCTAssertEqual(queue.states[article.id], .fetching)

        fetch.succeed("Retried copy")
        try await wait { queue.states[article.id] == nil }
        XCTAssertEqual(try store.readSnapshot(for: article.id)?.title, "Retried copy")
        XCTAssertEqual(fetch.urls, [article.sourceURL, article.sourceURL])
    }

    @MainActor
    func testRemovingAnActiveRequestDiscardsItsResultAndContinuesTheQueue() async throws {
        let store = try makeStore()
        let removed = try save("remove", in: store)
        let next = try save("next", in: store)
        let fetch = ControlledFetch()
        let queue = CaptureQueue(fetch: fetch.capture)

        queue.enqueue(removed, in: store)
        queue.enqueue(next, in: store)
        try await wait { fetch.urls.count == 1 }
        queue.remove(removed.id)
        try store.clearSnapshot(removed.id)
        XCTAssertNil(queue.states[removed.id])

        fetch.succeed("Stale")
        try await wait { fetch.urls.count == 2 }
        XCTAssertFalse(store.isCached(removed.id))
        XCTAssertNil(queue.states[removed.id])
        fetch.succeed("Next")
        try await wait { queue.states[next.id] == nil }
        XCTAssertEqual(fetch.urls, [removed.sourceURL, next.sourceURL])
        XCTAssertTrue(store.isCached(next.id))
    }

    @MainActor
    func testRemovingAnOfflineRequestKeepsItOutOfTheReconnectBatch() async throws {
        let store = try makeStore()
        let removed = try save("remove", in: store)
        let next = try save("next", in: store)
        let fetch = ControlledFetch()
        let queue = CaptureQueue(networkAvailable: false, fetch: fetch.capture)

        queue.enqueue(removed, in: store)
        queue.enqueue(next, in: store)
        queue.remove(removed.id)
        queue.setNetworkAvailable(true, in: store)
        try await wait { fetch.urls.count == 1 }
        XCTAssertEqual(fetch.urls, [next.sourceURL])
        XCTAssertNil(queue.states[removed.id])
        XCTAssertFalse(store.isCached(removed.id))

        fetch.succeed("Remaining copy")
        try await wait { queue.states.isEmpty }
    }

    @MainActor
    func testRetryQueuedDuringCancellationSurvivesTheOldFetchFailure() async throws {
        let store = try makeStore()
        let article = try save("inlet", in: store)
        let fetch = ControlledFetch()
        let queue = CaptureQueue(fetch: fetch.capture)

        queue.enqueue(article, in: store)
        try await wait { fetch.urls.count == 1 }
        queue.remove(article.id)
        queue.enqueue(article, in: store)
        XCTAssertEqual(queue.states[article.id], .queued)
        fetch.fail()
        try await wait { fetch.urls.count == 2 }
        XCTAssertEqual(queue.states[article.id], .fetching)
        fetch.succeed("Replacement")
        try await wait { queue.states[article.id] == nil }
        XCTAssertEqual(try store.readSnapshot(for: article.id)?.title, "Replacement")
    }

    @MainActor
    func testArchivedPrefetchRequiresAnExplicitRequest() async throws {
        let store = try makeStore()
        let article = try save("inlet", in: store)
        try store.toggleArchive(article.id)
        let archived = try XCTUnwrap(store.articles.first)
        let fetch = ControlledFetch()
        let queue = CaptureQueue(networkAvailable: false, fetch: fetch.capture)

        queue.enqueueInbox(in: store)
        queue.enqueue(archived, in: store)
        XCTAssertNil(queue.states[article.id])
        queue.enqueue(archived, in: store, allowArchived: true)
        XCTAssertEqual(queue.states[article.id], .waitingForConnection)
        queue.setNetworkAvailable(true, in: store)
        try await wait { fetch.urls.count == 1 }
        fetch.succeed("Archived copy")
        try await wait { queue.states[article.id] == nil }
        XCTAssertTrue(store.isCached(article.id))
        XCTAssertTrue(try XCTUnwrap(store.articles.first).isArchived)
    }

    @MainActor
    func testInboxResultIsDiscardedIfItsEntryWasArchivedDuringCapture() async throws {
        let store = try makeStore()
        let article = try save("inlet", in: store)
        let fetch = ControlledFetch()
        let queue = CaptureQueue(fetch: fetch.capture)

        queue.enqueueInbox(in: store)
        try await wait { fetch.urls.count == 1 }
        try store.toggleArchive(article.id)
        fetch.succeed("Inbox copy")
        try await wait { queue.states[article.id] == nil }
        XCTAssertFalse(store.isCached(article.id))
        XCTAssertEqual(store.articles.first?.title, article.title)
    }

    @MainActor
    func testFailedFetchKeepsItsFailureUntilRetried() async throws {
        let store = try makeStore()
        let article = try save("inlet", in: store)
        let fetch = ControlledFetch()
        let queue = CaptureQueue(fetch: fetch.capture)

        queue.enqueue(article, in: store)
        try await wait { fetch.urls.count == 1 }
        fetch.fail()
        try await wait { queue.states[article.id] == .failed("Synthetic publisher error") }
        queue.setNetworkAvailable(false, in: store)
        queue.setNetworkAvailable(true, in: store)
        XCTAssertEqual(queue.states[article.id], .failed("Synthetic publisher error"))
        XCTAssertFalse(store.isCached(article.id))

        queue.enqueue(article, in: store)
        try await wait { fetch.urls.count == 2 }
        fetch.succeed("Retried copy")
        try await wait { queue.states[article.id] == nil }
        XCTAssertTrue(store.isCached(article.id))
    }

    @MainActor
    func testQueuePreservesACopySavedManuallyDuringCapture() async throws {
        let store = try makeStore()
        let article = try save("inlet", in: store)
        let fetch = ControlledFetch()
        let queue = CaptureQueue(fetch: fetch.capture)

        queue.enqueue(article, in: store)
        try await wait { fetch.urls.count == 1 }
        let snapshot = PageSnapshot(data: Data("manual".utf8), originalURL: article.sourceURL,
                                    title: "Manually saved", format: .webArchive)
        try store.store(snapshot, for: article.id)
        fetch.succeed("Queued copy")
        try await wait { queue.states[article.id] == nil }
        XCTAssertEqual(try store.readSnapshot(for: article.id), snapshot)
    }

    @MainActor
    func testInboxFetchesUnreadBeforeReadWhileSkippingArchive() async throws {
        let store = try makeStore()
        let unread = try save("unread", in: store)
        let read = try save("read", in: store)
        let archived = try save("archived", in: store)
        try store.markOpened(read.id)
        try store.toggleArchive(archived.id)
        let fetch = ControlledFetch()
        let queue = CaptureQueue(fetch: fetch.capture)

        queue.enqueueInbox(in: store)
        try await wait { fetch.urls.count == 1 }
        XCTAssertEqual(fetch.urls, [unread.sourceURL])
        XCTAssertNil(queue.states[archived.id])
        fetch.succeed("Unread")
        try await wait { fetch.urls.count == 2 }
        fetch.succeed("Read")
        try await wait { queue.states.isEmpty }
        XCTAssertEqual(fetch.urls, [unread.sourceURL, read.sourceURL])
    }

    @MainActor
    private func makeStore() throws -> LibraryStore {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return try LibraryStore(metadataDirectory: directory.appending(path: "metadata"),
                                snapshotDirectory: directory.appending(path: "snapshots"))
    }

    @MainActor
    private func save(_ path: String, in store: LibraryStore) throws -> LibraryArticle {
        let url = try XCTUnwrap(URL(string: "https://example.invalid/\(path)"))
        let id = try store.saveLink(url)
        return try XCTUnwrap(store.articles.first(where: { $0.id == id }))
    }

    @MainActor
    private func wait(until condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        while clock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CaptureTimeout()
    }

    private struct CaptureTimeout: LocalizedError {
        var errorDescription: String? { "Timed out waiting for the capture queue." }
    }
}

@MainActor
private final class ControlledFetch {
    private(set) var urls: [URL] = []
    private var response: CheckedContinuation<PageSnapshot, any Error>?

    func capture(_ url: URL) async throws -> PageSnapshot {
        urls.append(url)
        XCTAssertNil(response, "Only one request may fetch at a time.")
        // The fixture intentionally completes even after cancellation so stale
        // successes and failures can reach the worker's commit boundary.
        return try await withCheckedThrowingContinuation { response = $0 }
    }

    func succeed(_ title: String) {
        resolve(.success(PageSnapshot(data: Data(title.utf8), originalURL: urls[urls.count - 1],
                                      title: title, format: .webArchive)))
    }

    func fail() { resolve(.failure(PublisherError())) }

    private func resolve(_ result: Result<PageSnapshot, any Error>) {
        let continuation = response
        response = nil
        XCTAssertNotNil(continuation)
        continuation?.resume(with: result)
    }

    private struct PublisherError: LocalizedError {
        var errorDescription: String? { "Synthetic publisher error" }
    }
}
