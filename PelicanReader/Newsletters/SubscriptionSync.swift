import Foundation
import Observation

@MainActor
@Observable
final class SubscriptionSync {
    private(set) var messages: [UUID: String] = [:]
    private(set) var active: Set<UUID> = []
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]

    func cancel(_ id: UUID) { tasks[id]?.cancel() }
    func cancelAll() { for task in tasks.values { task.cancel() } }

    func refresh(_ source: Subscription, days: Int?, scope: FeedClient.Scope, store: LibraryStore, gmail: GmailNewsletterService,
                 queue: CaptureQueue, excluding: @escaping () -> Set<UUID>) async {
        guard !Task.isCancelled, store.subscriptions.contains(source), !active.contains(source.id) else { return }
        if source.kind == .gmail && !gmail.hasStoredSession { return }
        let id = source.id
        active.insert(id)
        messages[id] = nil
        defer { active.remove(id); tasks[id] = nil }
        let task = Task { [self] in
            do {
                switch source.kind {
                case .gmail:
                    // One credential session can serve several labels, one page stream at a time.
                    while gmail.isRefreshing { try await Task.sleep(for: .milliseconds(150)) }
                    try Task.checkCancellation()
                    var saved = 0
                    let result = await gmail.refresh(label: source.source, historyDays: days, shouldImport: {
                        store.shouldImportNewsletter($0, excluding: excluding())
                    }, save: { item in
                        try Task.checkCancellation()
                        guard store.subscriptions.contains(source) else { throw SubscriptionError.removed }
                        if store.shouldImportNewsletter(item.sourceID, excluding: excluding()) {
                            try store.saveNewsletter(sourceID: item.sourceID, snapshot: item.snapshot)
                            saved += 1
                            self.messages[id] = "Imported \(saved)…"
                        }
                    })
                    switch result {
                    case .cancelled: throw CancellationError()
                    case .unavailable: messages[id] = "Connect Gmail to fetch this label."
                    default: messages[id] = gmail.statusMessage
                    }
                case .feed:
                    guard let url = LinkInput.parse(source.source) else { throw SubscriptionError.invalidURL }
                    let cutoff = days.map { Date().addingTimeInterval(-Double($0) * 86400) }
                    var cursor: FeedClient.Cursor?
                    var count = 0
                    let client = FeedClient()
                    repeat {
                        let feed = try await client.fetch(url, since: cutoff, scope: scope, continuing: cursor)
                        try Task.checkCancellation()
                        let added = try store.importFeed(feed, from: source)
                        if added > 0 { queue.enqueueInbox(in: store) }
                        count += added
                        messages[id] = "Imported \(count)…"
                        if feed.truncated {
                            messages[id] = "Added \(count). Further pages point to a different website and were skipped."
                            return
                        }
                        if feed.needsHistory {
                            let summary = count == 0 ? "No articles added." : "Added \(count) \(count == 1 ? "article" : "articles")."
                            messages[id] = "\(summary) Use Fetch history to check the remaining feed pages."
                            return
                        }
                        cursor = feed.continuation
                    } while cursor != nil
                    messages[id] = count == 0 ? "Feed is up to date." : "Added \(count) \(count == 1 ? "article" : "articles")."
                }
            } catch {
                messages[id] = Task.isCancelled || error is CancellationError
                    ? "Stopped. Items already imported are still in your library." : error.localizedDescription
            }
        }
        tasks[id] = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }
}
