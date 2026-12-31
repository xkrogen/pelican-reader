import Foundation
import Observation
import WebKit

@MainActor
@Observable
final class CaptureQueue {
    enum State: Equatable {
        case queued
        case waitingForConnection
        case fetching
        case failed(String)
    }

    typealias Fetch = @MainActor (URL) async throws -> PageSnapshot

    private struct Request {
        let id: UUID
        let allowArchived: Bool
        let replacing: Bool
    }

    private(set) var states: [UUID: State] = [:]
    private let fetch: Fetch?
    private var networkAvailable: Bool
    private var pending: [Request] = []
    private var active: Request?
    private var worker: Task<Void, Never>?

    init(networkAvailable: Bool = true, fetch: Fetch? = nil) {
        self.networkAvailable = networkAvailable
        self.fetch = fetch
    }

    func enqueue(_ article: LibraryArticle, in store: LibraryStore, allowArchived: Bool = false, replacing: Bool = false) {
        guard article.newsletterID == nil, allowArchived || !article.isArchived,
              active?.id != article.id, !pending.contains(where: { $0.id == article.id }),
              replacing || !store.isCached(article.id) else { return }
        pending.append(Request(id: article.id, allowArchived: allowArchived, replacing: replacing))
        states[article.id] = networkAvailable ? .queued : .waitingForConnection
        startWorker(in: store)
    }

    func setNetworkAvailable(_ available: Bool, in store: LibraryStore) {
        guard available != networkAvailable else { return }
        networkAvailable = available
        if !available, let active {
            pending.insert(active, at: 0)
            cancelActive()
        }
        for request in pending {
            states[request.id] = available ? .queued : .waitingForConnection
        }
        startWorker(in: store)
    }

    func remove(_ id: UUID) {
        pending.removeAll { $0.id == id }
        states.removeValue(forKey: id)
        if active?.id == id { cancelActive() }
    }

    func enqueueInbox(in store: LibraryStore) {
        let inbox = store.articles.filter { !$0.isArchived && $0.downloadOnDemand != true }
        for article in inbox.filter({ !$0.isRead }) + inbox.filter(\.isRead) {
            enqueue(article, in: store)
        }
    }

    private func cancelActive() {
        // Let a replacement be queued immediately. Only the canceled worker
        // releases its slot after the old fetch has finished unwinding.
        active = nil
        worker?.cancel()
    }

    private func startWorker(in store: LibraryStore) {
        guard networkAvailable, worker == nil, !pending.isEmpty else { return }
        worker = Task { await process(in: store) }
    }

    private func process(in store: LibraryStore) async {
        defer {
            worker = nil
            startWorker(in: store)
        }
        guard networkAvailable, !pending.isEmpty else { return }
        let fetch = self.fetch ?? Self.makeFetch(publishers: store.publisherLogins)
        while networkAvailable, !Task.isCancelled, !pending.isEmpty {
            let request = pending.removeFirst()
            let id = request.id
            guard let article = eligibleArticle(for: request, in: store) else {
                states.removeValue(forKey: id)
                continue
            }
            active = request
            states[id] = .fetching
            defer { active = nil }

            let result: Result<PageSnapshot, any Error>
            do {
                result = .success(try await fetch(article.sourceURL))
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled else { return }
            guard eligibleArticle(for: request, in: store) != nil else {
                states.removeValue(forKey: id)
                continue
            }
            do {
                try store.store(result.get(), for: id, replacing: request.replacing)
                if store.isCached(id) {
                    states.removeValue(forKey: id)
                } else {
                    states[id] = .failed("The offline storage limit is full.")
                }
            } catch {
                states[id] = .failed(error.localizedDescription)
            }
        }
    }

    private func eligibleArticle(for request: Request, in store: LibraryStore) -> LibraryArticle? {
        guard request.replacing || !store.isCached(request.id),
              let article = store.articles.first(where: { $0.id == request.id }),
              request.allowArchived || !article.isArchived else { return nil }
        return article
    }

    private static func makeFetch(publishers: [PublisherLogin]) -> Fetch {
        let browser = CaptureBrowser()
        // An offscreen web view still needs a phone viewport for responsive image selection.
        browser.webView.frame.size = CGSize(width: 393, height: 852)
        return { url in try await capture(url, in: browser, publishers: publishers) }
    }

    private static func capture(_ url: URL, in browser: CaptureBrowser, publishers: [PublisherLogin]) async throws -> PageSnapshot {
        // WebKit can suspend a detached view during script redirects. Keep the capture
        // in the foreground scene behind the app, outside hit testing and VoiceOver.
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.keyWindow
        let view = browser.webView
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.alpha = 0.01
        window?.insertSubview(view, at: 0)
        defer {
            view.stopLoading()
            view.removeFromSuperview()
        }
        browser.navigate(to: url, readerPublishers: publishers)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(25)
        var settledAt: ContinuousClock.Instant?
        while clock.now < deadline {
            if browser.isLoading {
                settledAt = nil
            } else {
                if let message = browser.errorMessage { throw FetchError.unavailable(message) }
                if settledAt == nil { settledAt = clock.now }
                if let settledAt, settledAt.duration(to: clock.now) >= .milliseconds(350) {
                    return try await browser.takeSnapshot(warmupLazyMedia: true)
                }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw FetchError.unavailable("The page didn’t finish loading. Try again or open the original.")
    }

    private enum FetchError: LocalizedError {
        case unavailable(String)

        var errorDescription: String? {
            switch self {
            case let .unavailable(message): message
            }
        }
    }
}
