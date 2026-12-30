import Foundation
import Observation

struct LibraryArticle: Codable, Identifiable, Equatable {
    let id: UUID
    let requestedURL: URL
    var resolvedURL: URL?
    var readingMetadata: PageReadingMetadata?
    var title: String
    let addedAt: Date
    var lastOpenedAt: Date?
    var readingProgress: Double?
    var isRead: Bool
    var isArchived: Bool
    let newsletterID: String?
    var priorityOverride: ReadingPriority?

    fileprivate var favorite: Bool?
    fileprivate var movedToSaved: Bool?
    fileprivate var newsletterCacheVersion: Int?

    var isFavorite: Bool { favorite ?? false }
    var isSaved: Bool { newsletterID == nil || movedToSaved == true }
    var displayDate: Date { newsletterID == nil ? addedAt : readingMetadata?.receivedAt ?? addedAt }

    var sourceURL: URL { resolvedURL ?? requestedURL }

    fileprivate var faviconHost: String? {
        let host = newsletterID == nil ? sourceURL.host() : readingMetadata?.senderDomain
        return host.map(SenderFavicon.publisherHost)
    }

    var displaySource: String {
        if let name = readingMetadata?.sourceName, !name.isEmpty { return name }
        if newsletterID != nil { return "Newsletter" }
        guard let host = sourceURL.host() else { return "Article" }
        let domain = host.lowercased().hasPrefix("www.") ? String(host.dropFirst(4)) : host
        // Older captures may predate site metadata.
        switch domain.lowercased() {
        case "nytimes.com": return "The New York Times"
        case "sfchronicle.com": return "San Francisco Chronicle"
        case "openai.com": return "OpenAI"
        case "github.com", "blog.github.com": return "GitHub"
        default: return domain
        }
    }

    var displayTitle: String {
        guard newsletterID == nil else { return title }
        let source = displaySource
        let whitespace = CharacterSet.whitespacesAndNewlines
        var headline = title.trimmingCharacters(in: whitespace)
        // A publisher may itself be the subject of a headline. Only remove
        // standalone branding, never a word inside the headline.
        let separators = "|｜-–—‒•·:»«›‹"
        for suffix in [false, true] {
            let options: String.CompareOptions = suffix ? [.anchored, .backwards, .caseInsensitive] : [.anchored, .caseInsensitive]
            guard let match = headline.range(of: source, options: options) else { continue }
            let remainder = suffix ? headline[..<match.lowerBound] : headline[match.upperBound...]
            let trimmed = remainder.trimmingCharacters(in: whitespace)
            guard let boundary = suffix ? trimmed.last : trimmed.first, separators.contains(boundary) else { continue }
            let rest = suffix ? trimmed.dropLast() : trimmed.dropFirst()
            if boundary == "-", remainder.count == trimmed.count,
               (suffix ? rest.last : rest.first)?.isWhitespace != true { continue }
            let candidate = rest.trimmingCharacters(in: whitespace)
            if !candidate.isEmpty && candidate.caseInsensitiveCompare(source) != .orderedSame {
                headline = candidate
            }
        }
        return headline.isEmpty ? title : headline
    }

    fileprivate init(url: URL, title: String, newsletterID: String? = nil) {
        id = UUID()
        requestedURL = url
        self.title = title
        self.newsletterID = newsletterID
        addedAt = Date()
        isRead = false
        isArchived = false
    }
}

enum CacheSelection: String, CaseIterable, Identifiable {
    case unread = "Unread"
    case archived = "Archived"
    case all = "All"

    var id: String { rawValue }

    func contains(_ article: LibraryArticle) -> Bool {
        switch self {
        case .unread: !article.isRead
        case .archived: article.isArchived
        case .all: true
        }
    }
}

private struct LibraryDocument: Codable {
    var version = 1
    var articles: [LibraryArticle] = []
    var importedNewsletterIDs: Set<String> = []
    var acceptedShareIDs: Set<UUID> = []
    var cacheLimitBytes = 1_000_000_000
    var publisherLogins: [PublisherLogin]?
    var splitInbox: Bool?
    var newsletterLabel: String?
    var priorityRules: [NewsletterRule]?
    var sortOrders: [String: LibrarySort]?
    var swipePreferences: SwipePreferences?
}

@MainActor
@Observable
final class LibraryStore {
    private var document: LibraryDocument
    private var sizes: [UUID: Int] = [:]
    private var icons: [UUID: SourceIcon.Favicon] = [:]
    private var publisherIcons: [String: SourceIcon.Favicon] = [:]
    @ObservationIgnored private var retryAfter: [String: Date] = [:]
    private let metadataURL: URL
    let snapshotDirectory: URL
    private(set) var snapshotRevision = 0

    var articles: [LibraryArticle] { document.articles }
    func sourceIcon(for article: LibraryArticle) -> Data? {
        article.faviconHost.flatMap { publisherIcons[$0]?.data }
    }

    func sourceIcon(for login: PublisherLogin) -> Data? {
        publisherIcons[SenderFavicon.publisherHost(for: login.id)]?.data
    }

    private func indexIconHosts() {
        publisherIcons.removeAll()
        for article in articles {
            guard let icon = icons[article.id], let host = article.faviconHost else { continue }
            indexPublisherIcon(icon, for: host)
        }
        for login in publisherLogins {
            guard let icon = login.metadata?.icon.flatMap(SourceIcon.cachedFavicon) else { continue }
            indexPublisherIcon(icon, for: SenderFavicon.publisherHost(for: login.id))
        }
    }

    private func indexPublisherIcon(_ icon: SourceIcon.Favicon, for host: String) {
        if icon.rank > (publisherIcons[host]?.rank ?? 0) {
            publisherIcons[host] = icon
        }
    }

    var cacheUsageBytes: Int { sizes.values.reduce(0, +) }
    var cacheLimitBytes: Int { document.cacheLimitBytes }
    var publisherLogins: [PublisherLogin] { document.publisherLogins ?? [] }
    var splitInbox: Bool { document.splitInbox ?? false }
    var newsletterLabel: String { document.newsletterLabel ?? "newsletters" }
    var priorityRules: [NewsletterRule] { document.priorityRules ?? [] }
    var swipePreferences: SwipePreferences { document.swipePreferences ?? .defaults }

    func setSwipePreferences(_ preferences: SwipePreferences) throws {
        guard preferences != swipePreferences else { return }
        try edit { $0.swipePreferences = preferences }
    }

    func priority(for article: LibraryArticle) -> ReadingPriority {
        article.priorityOverride ?? matchingRule(for: article)?.priority ?? .p3
    }

    func matchingRule(for article: LibraryArticle) -> NewsletterRule? {
        priorityRules.lazy.filter { $0.matches(article) }.max { $0.specificity < $1.specificity }
    }

    func setPriority(_ priority: ReadingPriority?, for id: UUID) throws {
        try update(id) { $0.priorityOverride = priority }
    }

    func saveRule(_ rule: NewsletterRule) throws {
        let pattern = rule.normalizedPattern
        guard !pattern.isEmpty else { throw LibraryError.emptyPriorityRulePattern }
        var rules = priorityRules
        guard !rules.contains(where: { $0.id != rule.id && $0.kind == rule.kind && $0.normalizedPattern == pattern }) else {
            throw LibraryError.duplicatePriorityRule
        }
        var updated = rule
        updated.pattern = rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = rules.firstIndex(where: { $0.id == rule.id }) {
            rules[index] = updated
        } else {
            rules.append(updated)
        }
        try edit { $0.priorityRules = rules }
    }

    func deleteRule(_ id: UUID) throws {
        try edit { $0.priorityRules = priorityRules.filter { $0.id != id } }
    }

    func sortOrder(for section: LibrarySection) -> LibrarySort {
        document.sortOrders?[section.rawValue] ?? .recency
    }

    func setSortOrder(_ sort: LibrarySort, for section: LibrarySection) throws {
        guard sort != sortOrder(for: section) else { return }
        var orders = document.sortOrders ?? [:]
        orders[section.rawValue] = sort
        try edit { $0.sortOrders = orders }
    }

    func sorted(_ articles: [LibraryArticle], by sort: LibrarySort) -> [LibraryArticle] {
        switch sort {
        case .recency:
            return articles.sorted { $0.displayDate > $1.displayDate }
        case .priority:
            return articles.map { (article: $0, priority: priority(for: $0).rawValue) }.sorted { first, second in
                if first.priority != second.priority { return first.priority < second.priority }
                return first.article.displayDate > second.article.displayDate
            }.map(\.article)
        case .title, .source:
            return articles.map { (article: $0, label: sort == .title ? $0.displayTitle : $0.displaySource) }.sorted { first, second in
                let comparison = first.label.localizedStandardCompare(second.label)
                if comparison != .orderedSame { return comparison == .orderedAscending }
                return first.article.displayDate > second.article.displayDate
            }.map(\.article)
        }
    }

    init(metadataDirectory: URL, snapshotDirectory: URL) throws {
        metadataURL = metadataDirectory.appending(path: "Library.json")
        self.snapshotDirectory = snapshotDirectory
        try FileManager.default.createDirectory(at: metadataDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: metadataURL.path(percentEncoded: false)) {
            document = try Self.decode(Data(contentsOf: metadataURL))
        } else {
            document = LibraryDocument()
        }
        try refreshCacheIndex()
    }

    static func openDefault() throws -> LibraryStore {
        let files = FileManager.default
        let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
        let cache = try files.url(for: .cachesDirectory, in: .userDomainMask,
                                  appropriateFor: nil, create: true)
        #if DEBUG
        let testArguments = ProcessInfo.processInfo.arguments
        if let index = testArguments.firstIndex(of: "-library-test-id"),
           testArguments.indices.contains(index + 1),
           let testID = UUID(uuidString: testArguments[index + 1]) {
            let name = "PelicanTests-\(testID.uuidString)"
            return try LibraryStore(metadataDirectory: support.appending(path: name),
                                    snapshotDirectory: cache.appending(path: name))
        }
        #endif
        return try LibraryStore(metadataDirectory: support.appending(path: "PelicanReader"),
                                snapshotDirectory: cache.appending(path: "PelicanReader"))
    }

    @discardableResult
    func saveLink(_ url: URL) throws -> UUID {
        guard LinkInput.parse(url.absoluteString) != nil else { throw InboxError.invalidEntry }
        if let existing = document.articles.first(where: {
            $0.newsletterID == nil && ($0.requestedURL == url || $0.resolvedURL == url)
        }) {
            return existing.id
        }
        let entry = LibraryArticle(url: url, title: url.host() ?? url.absoluteString)
        try edit { $0.articles.insert(entry, at: 0) }
        return entry.id
    }

    func drain(_ inbox: SharedInbox) throws {
        var firstFailure: (any Error)?
        for file in try inbox.pendingFiles() {
            do {
                let link = try inbox.read(file)
                if !document.acceptedShareIDs.contains(link.id) {
                    try edit {
                        let exists = $0.articles.contains {
                            $0.newsletterID == nil && ($0.requestedURL == link.url || $0.resolvedURL == link.url)
                        }
                        if !exists {
                            $0.articles.insert(
                                LibraryArticle(url: link.url, title: link.url.host() ?? link.url.absoluteString),
                                at: 0
                            )
                        }
                        $0.acceptedShareIDs.insert(link.id)
                    }
                }
                // If the app stops between commit and removal, the receipt prevents replay.
                try FileManager.default.removeItem(at: file)
            } catch {
                if firstFailure == nil { firstFailure = error }
            }
        }
        if let firstFailure { throw firstFailure }
    }

    func rememberPublisher(_ login: PublisherLogin) throws {
        var logins = publisherLogins
        guard !logins.contains(where: { $0.url == login.url }) else { return }
        logins.removeAll { $0.id == login.id }
        logins.append(login)
        try edit { $0.publisherLogins = logins.sorted { $0.name < $1.name } }
    }

    func cachePublisherMetadata(
        fetch: (PublisherLogin) async -> PublisherLogin.Metadata? = { await PublisherLogin.Metadata.fetch(for: $0) }
    ) async throws {
        for login in publisherLogins where login.metadata == nil {
            guard !Task.isCancelled else { return }
            guard let metadata = await fetch(login), !Task.isCancelled,
                  let index = publisherLogins.firstIndex(of: login) else { continue }
            try edit { $0.publisherLogins?[index].metadata = metadata }
        }
    }

    func removePublisher(_ login: PublisherLogin) throws {
        try edit { $0.publisherLogins = publisherLogins.filter { $0.id != login.id } }
    }

    func setSplitInbox(_ enabled: Bool) throws {
        try edit { $0.splitInbox = enabled }
    }

    func moveToSaved(_ id: UUID) throws {
        try update(id) {
            $0.movedToSaved = true
            $0.isArchived = false
        }
    }

    func setNewsletterLabel(_ name: String) throws {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, label.utf8.count <= 255, !label.contains(where: \.isNewline) else {
            throw LibraryError.invalidNewsletterLabel
        }
        if label != newsletterLabel { try edit { $0.newsletterLabel = label } }
    }

    func shouldImportNewsletter(_ sourceID: String, excluding copies: Set<UUID> = []) -> Bool {
        if let item = articles.first(where: { $0.newsletterID == sourceID }) {
            return !item.isArchived && !isCached(item.id) && !copies.contains(item.id)
        }
        return !document.importedNewsletterIDs.contains(sourceID)
    }

    func saveNewsletter(sourceID: String, snapshot: PageSnapshot) throws {
        if let existing = articles.first(where: { $0.newsletterID == sourceID }) {
            if !isCached(existing.id) { try store(snapshot, for: existing.id) }
            return
        }
        guard !document.importedNewsletterIDs.contains(sourceID) else { return }
        let article = LibraryArticle(url: snapshot.originalURL, title: snapshot.title, newsletterID: sourceID)
        try edit {
            $0.articles.insert(article, at: 0)
            $0.importedNewsletterIDs.insert(sourceID)
        }
        try store(snapshot, for: article.id)
    }

    func isCached(_ id: UUID) -> Bool { sizes[id] != nil }

    func readSnapshot(for id: UUID) throws -> PageSnapshot? {
        guard isCached(id) else { return nil }
        let file = snapshotFile(for: id)
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
            try clearSnapshot(id)
            return nil
        }
        do {
            return try PropertyListDecoder().decode(PageSnapshot.self, from: Data(contentsOf: file))
        } catch is DecodingError {
            try clearSnapshot(id)
            return nil
        }
    }

    func needsNewsletterUpgrade(_ article: LibraryArticle) -> Bool {
        article.newsletterID != nil && (article.newsletterCacheVersion ?? 0) < 2 && isCached(article.id)
    }

    func store(_ snapshot: PageSnapshot, for id: UUID, replacing: Bool = false) throws {
        guard replacing || !isCached(id), articles.contains(where: { $0.id == id }) else { return }
        try writeSnapshot(snapshot, for: id)
    }

    private func writeSnapshot(_ snapshot: PageSnapshot, for id: UUID) throws {
        let data = try PropertyListEncoder().encode(snapshot)
        let isNewsletter = articles.first { $0.id == id }?.newsletterID != nil
        let icon = isNewsletter
            ? snapshot.readingMetadata?.senderDomain.flatMap { publisherIcons[SenderFavicon.publisherHost(for: $0)] }
            : snapshot.readingMetadata?.icon.flatMap(SourceIcon.normalizedFavicon)
        let totalSize = data.count + (icon?.data.count ?? 0)
        guard totalSize <= cacheLimitBytes else { throw LibraryError.snapshotTooLarge }
        if isCached(id) {
            // A larger replacement must survive the same retention policy as trimCache.
            // Never overwrite the old file only to immediately evict the new one.
            let reserved = retentionOrder.prefix { $0.id != id }.reduce(0) { $0 + (sizes[$1.id] ?? 0) }
            guard totalSize <= cacheLimitBytes - reserved else { throw LibraryError.replacementDoesNotFit }
        }
        try FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
        try data.write(to: snapshotFile(for: id), options: .atomic)
        snapshotRevision += 1
        if let icon, (try? icon.data.write(to: iconFile(for: id), options: .atomic)) != nil {
            icons[id] = icon
        } else {
            try? FileManager.default.removeItem(at: iconFile(for: id))
            icons.removeValue(forKey: id)
        }
        sizes[id] = data.count + (icons[id]?.data.count ?? 0)
        try trimCache()
        try update(id) { article in
            if article.newsletterID != nil { article.newsletterCacheVersion = 3 }
            article.title = snapshot.title
            if let metadata = snapshot.readingMetadata {
                article.readingMetadata = metadata.withIcon(nil)
            } else if article.resolvedURL != snapshot.originalURL {
                article.readingMetadata = nil
            }
            article.resolvedURL = snapshot.originalURL
        }
        indexIconHosts()
    }

    func setReadingProgress(_ progress: Double, for id: UUID) throws {
        guard progress.isFinite, let article = articles.first(where: { $0.id == id }) else { return }
        let normalized = min(1, max(0, progress))
        guard article.readingProgress != normalized else { return }
        try update(id) { $0.readingProgress = normalized }
    }

    func markOpened(_ id: UUID) throws {
        try update(id) { $0.isRead = true; $0.lastOpenedAt = Date() }
    }

    func toggleRead(_ id: UUID) throws {
        try update(id) { $0.isRead.toggle() }
    }

    func toggleFavorite(_ id: UUID) throws {
        try update(id) { $0.favorite = !$0.isFavorite }
    }

    func toggleArchive(_ id: UUID) throws {
        try update(id) { $0.isArchived.toggle() }
    }

    func delete(_ id: UUID) throws {
        try clearSnapshot(id)
        try edit { $0.articles.removeAll { $0.id == id } }
    }

    func clearSnapshot(_ id: UUID) throws {
        let url = snapshotFile(for: id)
        if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: url)
        }
        let icon = iconFile(for: id)
        if FileManager.default.fileExists(atPath: icon.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: icon)
        }
        if sizes.removeValue(forKey: id) != nil { snapshotRevision += 1 }
        if icons.removeValue(forKey: id) != nil { indexIconHosts() }
    }

    func clearSnapshots(_ selection: CacheSelection) throws {
        for article in articles where selection.contains(article) {
            try clearSnapshot(article.id)
        }
    }

    func setCacheLimit(_ bytes: Int) throws {
        guard bytes > 0 else { throw LibraryError.invalidLibrary }
        try edit { $0.cacheLimitBytes = bytes }
        try trimCache()
    }

    func exportBackup(draining inbox: SharedInbox? = nil) throws -> Data {
        if let inbox { try drain(inbox) }
        return try JSONEncoder().encode(document)
    }

    func restoreBackup(_ data: Data) throws {
        var restored = try Self.decode(data)
        guard articles.isEmpty else { throw LibraryError.restoreRequiresEmptyLibrary }
        for file in try FileManager.default.contentsOfDirectory(at: snapshotDirectory, includingPropertiesForKeys: nil)
            where file.pathExtension == "snapshot" || file.lastPathComponent.hasSuffix(".icon.png") {
            try FileManager.default.removeItem(at: file)
        }
        sizes.removeAll()
        icons.removeAll()
        restored.acceptedShareIDs.formUnion(document.acceptedShareIDs)
        restored.importedNewsletterIDs.formUnion(document.importedNewsletterIDs)
        try commit(restored)
        try refreshCacheIndex()
    }

    func refreshCacheIndex() throws {
        snapshotRevision += 1
        try reconcileSnapshots()
        try loadIcons()
        try trimCache()
        indexIconHosts()
    }

    private static func decode(_ data: Data) throws -> LibraryDocument {
        var value = try JSONDecoder().decode(LibraryDocument.self, from: data)
        let publisherIDs = (value.publisherLogins ?? []).map(\.id)
        let rules = value.priorityRules ?? []
        let rulesByKind = Dictionary(grouping: rules, by: \.kind)
        if let label = value.newsletterLabel {
            guard !label.isEmpty, label.utf8.count <= 255,
                  !label.contains(where: \.isNewline),
                  label == label.trimmingCharacters(in: .whitespacesAndNewlines) else {
                throw LibraryError.invalidLibrary
            }
        }
        guard value.version == 1, value.cacheLimitBytes > 0,
              Set(publisherIDs).count == publisherIDs.count,
              Set(rules.map(\.id)).count == rules.count,
              rulesByKind.values.allSatisfy({ rules in
                  let patterns = Set(rules.map(\.normalizedPattern))
                  return !patterns.contains("") && patterns.count == rules.count
              }),
              Set(value.articles.map(\.id)).count == value.articles.count,
              value.articles.allSatisfy({ article in
                  LinkInput.parse(article.requestedURL.absoluteString) != nil
                      && (article.resolvedURL.map { LinkInput.parse($0.absoluteString) != nil } ?? true)
              }) else {
            throw LibraryError.invalidLibrary
        }
        for index in value.articles.indices {
            if let metadata = value.articles[index].readingMetadata {
                value.articles[index].readingMetadata = metadata.withIcon(nil)
            }
        }
        return value
    }

    private func update(_ id: UUID, _ apply: (inout LibraryArticle) -> Void) throws {
        guard let index = document.articles.firstIndex(where: { $0.id == id }) else { return }
        try edit { apply(&$0.articles[index]) }
    }

    private func edit(_ apply: (inout LibraryDocument) -> Void) throws {
        var next = document
        apply(&next)
        try commit(next)
    }

    private func commit(_ next: LibraryDocument) throws {
        try JSONEncoder().encode(next).write(to: metadataURL, options: .atomic)
        let publishersChanged = document.publisherLogins != next.publisherLogins
        document = next
        if publishersChanged { indexIconHosts() }
    }

    // Share lookups by domain, but keep each offline copy independently
    // usable when another message is deleted or evicted.
    func refreshSenderIcons(
        accountID: String,
        canContinue: () -> Bool,
        lookup: (GmailNewsletterID) async throws -> String?,
        fetch: (String) async -> Data?
    ) async {
        var fetchedIcons: [String: SourceIcon.Favicon] = [:]
        for item in articles.sorted(by: { $0.displayDate > $1.displayDate }) {
            guard !Task.isCancelled, canContinue() else { return }
            guard let source = item.newsletterID, let identity = GmailNewsletterID(sourceID: source),
                  identity.accountID == accountID, isCached(item.id),
                  let current = articles.first(where: { $0.id == item.id }) else { continue }
            var domain = current.readingMetadata?.senderDomain
            if current.newsletterCacheVersion == 2 {
                do {
                    domain = try await lookup(identity)
                } catch GmailNewsletterClient.Failure.httpStatus(404) {
                    domain = nil
                } catch {
                    // Stop the migration on transient errors, including Gmail rate limits.
                    return
                }
                guard !Task.isCancelled, canContinue() else { return }
                guard isCached(item.id), articles.first(where: { $0.id == item.id })?.newsletterCacheVersion == 2 else { continue }
                do {
                    try update(item.id) {
                        let metadata = $0.readingMetadata ?? PageReadingMetadata(publishedAt: nil, text: nil)
                        $0.readingMetadata = metadata.withSenderDomain(domain)
                        $0.newsletterCacheVersion = 3
                    }
                } catch { return }
            }
            guard let domain else { continue }
            let host = SenderFavicon.publisherHost(for: domain)
            if fetchedIcons[host] == nil,
               (publisherIcons[host]?.resolution ?? 0) < SourceIcon.faviconPixelSize,
               (retryAfter[host] ?? .distantPast) < Date(),
               cacheUsageBytes < cacheLimitBytes || icons[item.id] != nil {
                let result = await fetch(domain)
                guard !Task.isCancelled, canContinue() else { return }
                let fetched = result.flatMap(SourceIcon.normalizedFavicon)
                fetchedIcons[host] = fetched
                if (fetched?.resolution ?? 0) < SourceIcon.faviconPixelSize ||
                    (fetched?.rank ?? 0) <= (publisherIcons[host]?.rank ?? 0) {
                    retryAfter[host] = Date().addingTimeInterval(6 * 3600)
                }
            }
            guard let size = sizes[item.id],
                  articles.first(where: { $0.id == item.id })?.readingMetadata?.senderDomain == domain else { continue }
            let previous = icons[item.id]
            let available = cacheLimitBytes - cacheUsageBytes + (previous?.data.count ?? 0)
            let candidates = [fetchedIcons[host], publisherIcons[host]].compactMap { $0 }
            guard let icon = candidates.filter({
                $0.rank > (previous?.rank ?? 0) && $0.data.count <= available
            }).max(by: { $0.rank < $1.rank }) else { continue }
            do {
                try icon.data.write(to: iconFile(for: item.id), options: .atomic)
                sizes[item.id] = size - (previous?.data.count ?? 0) + icon.data.count
                icons[item.id] = icon
                indexPublisherIcon(icon, for: host)
            } catch { continue }
        }
    }

    private func iconFile(for id: UUID) -> URL {
        snapshotDirectory.appending(path: id.uuidString).appendingPathExtension("icon.png")
    }

    private func loadIcons() throws {
        icons.removeAll()
        // Version 2 stored arbitrary email banners in the same sidecar. Discard
        // those without opening or rewriting the saved message.
        let obsolete = Set(articles.filter {
            $0.newsletterID != nil && ($0.newsletterCacheVersion ?? 0) < 3
        }.map(\.id))
        for file in try FileManager.default.contentsOfDirectory(at: snapshotDirectory, includingPropertiesForKeys: [.fileSizeKey])
            where file.lastPathComponent.hasSuffix(".icon.png") {
            let name = String(file.lastPathComponent.dropLast(".icon.png".count))
            guard let id = UUID(uuidString: name), !obsolete.contains(id), sizes[id] != nil,
                  let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 100_000,
                  let bytes = try? Data(contentsOf: file), bytes.count == size,
                  let icon = SourceIcon.cachedFavicon(bytes) else {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            icons[id] = icon
            sizes[id, default: 0] += bytes.count
        }
    }

    private func snapshotFile(for id: UUID) -> URL {
        snapshotDirectory.appending(path: id.uuidString).appendingPathExtension("snapshot")
    }

    private func reconcileSnapshots() throws {
        let ids = Set(articles.map(\.id))
        sizes.removeAll()
        try FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
        for file in try FileManager.default.contentsOfDirectory(
            at: snapshotDirectory, includingPropertiesForKeys: [.fileSizeKey],
            options: .skipsHiddenFiles
        ) where file.pathExtension == "snapshot" {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  ids.contains(id) else {
                try FileManager.default.removeItem(at: file)
                continue
            }
            sizes[id] = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
        }
    }

    private var retentionOrder: [LibraryArticle] {
        articles.filter { isCached($0.id) }.sorted {
            let first = retentionPriority($0), second = retentionPriority($1)
            if first != second { return first > second }
            return ($0.lastOpenedAt ?? $0.addedAt) > ($1.lastOpenedAt ?? $1.addedAt)
        }
    }

    private func trimCache() throws {
        var remaining = cacheLimitBytes
        for article in retentionOrder {
            guard let size = sizes[article.id] else { continue }
            if size <= remaining {
                remaining -= size
            } else {
                try clearSnapshot(article.id)
            }
        }
    }

    private func retentionPriority(_ article: LibraryArticle) -> Int {
        (article.isArchived ? 0 : 2) + (article.isRead ? 0 : 1)
    }
}

enum LibraryError: LocalizedError {
    case invalidLibrary
    case replacementDoesNotFit
    case snapshotTooLarge
    case restoreRequiresEmptyLibrary
    case offlineCopyExists
    case invalidNewsletterLabel
    case emptyPriorityRulePattern
    case duplicatePriorityRule

    var errorDescription: String? {
        switch self {
        case .invalidLibrary: "This library backup is invalid or uses an unsupported version."
        case .replacementDoesNotFit: "The updated copy won’t fit. The previous copy is still available."
        case .snapshotTooLarge: "This article is larger than the current offline storage limit."
        case .restoreRequiresEmptyLibrary: "A backup can be restored only into an empty library."
        case .offlineCopyExists: "This article already has an offline copy. Clear it to save a new one."
        case .invalidNewsletterLabel: "Enter a Gmail label name."
        case .emptyPriorityRulePattern: "Enter a value for this newsletter rule."
        case .duplicatePriorityRule: "A newsletter priority rule already uses this match. Edit that rule to change its priority."
        }
    }
}
