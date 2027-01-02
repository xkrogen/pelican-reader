import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct LibraryView: View {
    @State private var store: LibraryStore?
    @State private var loadError: String?
    @State private var showTutorial = false
    private let tutorialHistory = TutorialHistory.forLaunch()

    var body: some View {
        Group {
            if let store {
                LibraryTabs(store: store, showTutorial: $showTutorial)
            } else if let loadError {
                ContentUnavailableView("Library unavailable", systemImage: "exclamationmark.triangle",
                                       description: Text(loadError))
            } else {
                ProgressView("Opening library")
            }
        }
        .task {
            guard store == nil && loadError == nil else { return }
            do {
                let existingLibrary = TutorialHistory.existingDefaultLibrary()
                store = try LibraryStore.openDefault()
                showTutorial = tutorialHistory?.shouldPresent(existingLibrary: existingLibrary) ?? false
            }
            catch { loadError = error.localizedDescription }
        }
        .fullScreenCover(isPresented: $showTutorial) {
            ReaderTutorial {
                tutorialHistory?.complete()
                showTutorial = false
            }
            .interactiveDismissDisabled()
        }
    }
}

private struct LibraryTabs: View {
    private enum Tab { case inbox, saved, archive, settings }
    @State private var filters = LibraryFilters()
    @State private var rulePresentation: RulePresentation?
    @State private var editingTags: LibraryArticle?
    @State private var searching = false
    @State private var searchText = ""
    @State private var searchResults: LibrarySearchResults?
    @State private var selecting = false
    @State private var selected: Set<UUID> = []
    @State private var choosingOriginal = false
    @State private var confirmingBulkDelete = false

    let store: LibraryStore
    @Binding var showTutorial: Bool

    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = Tab.inbox
    @State private var queue = CaptureQueue(networkAvailable: false)
    @State private var gmail: GmailNewsletterService = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-enable-test-fixtures"),
           ProcessInfo.processInfo.arguments.contains("-gmail-test-account") {
            return GmailTestAccount.service()
        }
        #endif
        return GmailNewsletterService()
    }()
    @State private var networkPathAvailable = false
    #if DEBUG
    @State private var simulateOffline = false
    #endif
    @State private var newsletterRequests: Set<UUID> = []
    @State private var newsletterTasks: [UUID: Task<Void, Never>] = [:]
    @State private var newsletterFailures: [UUID: String] = [:]
    @State private var clearedNewsletters: Set<UUID> = []
    @AppStorage("saveNewsletterImages") private var saveNewsletterImages = true
    @State private var senderIconsPending = false
    @State private var senderIcons: Task<Void, Never>?
    @State private var subscriptionSync = SubscriptionSync()
    @State private var newsletterRefresh: Task<Void, Never>?
    @State private var reader: OpenArticle?
    @State private var browser: BrowserRequest?
    @State private var addingPublisher = false
    @State private var addingLink = false
    @State private var linkText = ""
    @State private var linkError: String?
    @State private var feedback: String?
    @State private var backup: LibraryBackup?
    @State private var exporting = false
    @State private var importing = false

    private var hasConnection: Bool {
        #if DEBUG
        if simulateOffline { return false }
        #endif
        return networkPathAvailable
    }

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack { list(archived: false, saved: store.splitInbox ? false : nil) }
                .tabItem { Label("Inbox", systemImage: "tray") }
                .tag(Tab.inbox)
            if store.splitInbox {
                NavigationStack { list(archived: false, saved: true) }
                    .tabItem { Label("Saved", systemImage: "bookmark") }
                    .tag(Tab.saved)
            }
            NavigationStack { list(archived: true, saved: nil) }
                .tabItem { Label("Archive", systemImage: "archivebox") }
                .tag(Tab.archive)
            NavigationStack { settings }
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(Tab.settings)
        }
        .onChange(of: tab) { _, _ in
            selecting = false
            selected.removeAll()
            filters = LibraryFilters()
            closeSearch()
        }
        .task {
            refreshLocal()
            for await connected in ConnectionUpdates.stream() {
                networkPathAvailable = connected
            }
        }
        // Fill missing entries on add, upgrade or reconnect, independent of Settings visits.
        .task(id: hasConnection ? store.publisherLogins.map(\.url) : []) {
            guard hasConnection else { return }
            do { try await store.cachePublisherMetadata() }
            catch { feedback = error.localizedDescription }
        }
        .onChange(of: saveNewsletterImages) { _, enabled in
            if enabled { scheduleSenderIcons() } else { senderIcons?.cancel(); senderIcons = nil }
        }
        .onChange(of: gmail.account?.id) { previous, _ in
            guard previous != nil else { return }
            senderIcons?.cancel()
            senderIcons = nil
        }
        .onChange(of: hasConnection) { _, connected in
            queue.setNetworkAvailable(connected && scenePhase != .background, in: store)
            if connected && scenePhase == .active {
                refreshLocal()
                resumeNewsletterCopies()
                scheduleNewsletterRefresh()
            } else if !connected {
                cancelNewsletterWork()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                queue.setNetworkAvailable(hasConnection, in: store)
                refreshLocal()
                resumeNewsletterCopies()
                scheduleNewsletterRefresh()
            } else if phase == .background {
                queue.setNetworkAvailable(false, in: store)
                cancelNewsletterWork()
            }
        }
        .sheet(item: $rulePresentation) { request in
            NewsletterRuleEditor(store: store, article: request.article, rule: request.rule)
        }
        .sheet(item: $editingTags) { article in
            LibraryTagsView(store: store, article: article)
        }
        .onChange(of: store.snapshotRevision) { _, _ in
            guard let current = reader, current.snapshot.mediaRemoved == true,
                  let item = store.articles.first(where: { $0.id == current.id }),
                  let updated = try? store.readSnapshot(for: item.id), updated.mediaRemoved != true else { return }
            reader = OpenArticle(id: item.id, displayTitle: item.displayTitle, snapshot: updated,
                                 archived: item.isArchived, readingProgress: item.readingProgress ?? current.readingProgress)
        }
        .sheet(item: $reader) { original in
            let article = reader ?? original
            ArticleSheet(article: article, publishers: store.publisherLogins, isOnline: hasConnection, savedTitle: { url in
                store.articles.first { $0.newsletterID == nil && ($0.requestedURL == url || $0.sourceURL == url) && $0.title != url.host() && $0.title != url.absoluteString }?.displayTitle
            }, onReady: {
                perform { try store.markOpened(article.id) }
            }, onProgress: { progress in
                perform { try store.setReadingProgress(progress, for: article.id) }
            }, onSaveLink: { url in
                try saveLink(url, restoreArchived: true)
            }, onCorruptCopy: {
                if reader?.snapshot.mediaRemoved == article.snapshot.mediaRemoved {
                    perform { try store.clearSnapshot(article.id) }
                }
            }, onFetchCopy: {
                if let current = store.articles.first(where: { $0.id == article.id }) {
                    fetchCopy(current)
                }
            }, onArchive: {
                if let current = store.articles.first(where: { $0.id == article.id }) { toggleArchive(current) }
            }, onMarkUnread: {
                if let current = store.articles.first(where: { $0.id == article.id }), current.isRead { perform { try store.toggleRead(current.id) } }
            })
        }
        .sheet(isPresented: $addingLink) {
            NavigationStack {
                VStack(spacing: 20) {
                    Text("Paste or type a link to save it for later.")
                    TextField("URL", text: $linkText)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                    Button("Save link") {
                        submitLink(linkText)
                    }
                    .disabled(linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let linkError {
                        Text(linkError).foregroundStyle(.red).accessibilityIdentifier("link-error")
                    }
                    Button("Paste", systemImage: "doc.on.clipboard") {
                        guard let text = UIPasteboard.general.string ?? UIPasteboard.general.url?.absoluteString else {
                            linkError = "Could not read a link from the clipboard."
                            return
                        }
                        linkText = text
                        submitLink(text)
                    }
                }
                .padding()
                .navigationTitle("Add link")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { addingLink = false } }
            }
            .presentationDetents([.large])
        }
        .sheet(item: $browser) { request in
            BrowserSheet(initialURL: request.url, onSnapshot: { snapshot, initialPageURL in
                // Only the original location or its initial redirect belongs to the saved entry.
                let isOriginal = snapshot.originalURL == request.url || snapshot.originalURL == initialPageURL
                try saveSnapshot(snapshot, for: isOriginal ? request.articleID : nil)
            })
        }
        .alert("Pelican Reader", isPresented: Binding(
            get: { feedback != nil },
            set: { if !$0 { feedback = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(feedback ?? "")
        }
        .fileExporter(isPresented: $exporting, document: backup, contentType: .json,
                      defaultFilename: "Pelican Reader Library") { result in
            if case let .failure(error) = result { feedback = error.localizedDescription }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            perform {
                let url = try result.get()
                let opened = url.startAccessingSecurityScopedResource()
                defer { if opened { url.stopAccessingSecurityScopedResource() } }
                try store.restoreBackup(Data(contentsOf: url))
                tab = .inbox
                refreshLocal()
                scheduleNewsletterRefresh()
            }
        }
    }

    private func closeSearch() {
        searching = false
        searchText = ""
        searchResults = nil
    }

    private func list(archived: Bool, saved: Bool?) -> some View {
        let allEntries = store.articles.filter {
            $0.isArchived == archived && (saved == nil || $0.isSaved == saved)
        }
        let active = tab == (archived ? .archive : saved == true ? .saved : .inbox)
        let now = Date()
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let pending = !query.isEmpty && searchResults?.query != query
        let sectionEntries = query.isEmpty ? allEntries : allEntries.filter {
            !pending && searchResults?.ids.contains($0.id) == true
        }
        let items = sectionEntries.map { article in
            var item = article.filterItem
            item.tags = store.tags(for: article)
            return item
        }
        let availableSources = filters.sourceCounts(items, now: now)
        let section: LibrarySection = archived ? .archive : (saved == true ? .saved : .inbox)
        let filtered = zip(sectionEntries, items).compactMap { article, item in
            filters.matches(item, now: now) ? article : nil
        }
        let entries = store.sorted(filtered, by: store.sortOrder(for: section))
        return List {
            if filters.isActive {
                HStack {
                    let summary = (filters.read == .all ? [] : [filters.read.rawValue]) + (filters.age == .all ? [] : [filters.age.rawValue]) + filters.sources.sorted()
                    let badges = (filters.favoritesOnly ? ["Favorites"] : []) + summary + filters.tags.sortedByName.map(\.name)
                    Text(badges.joined(separator: " · ")).font(.subheadline.weight(.medium)).lineLimit(2)
                    Spacer()
                    Button("Clear filters") { filters = LibraryFilters() }
                        .fixedSize().buttonStyle(.borderless).disabled(selecting)
                }
                .font(.subheadline)
                .listRowBackground(Color.accentColor.opacity(0.06))
            }
            if pending {
                ProgressView("Searching…").frame(maxWidth: .infinity).listRowSeparator(.hidden)
            } else if !query.isEmpty && entries.isEmpty {
                ContentUnavailableView("No results", systemImage: "magnifyingglass",
                    description: Text(filters.isActive ? "Try another search or clear the filters." : "Search titles, sources, tags and downloaded text."))
                    .listRowSeparator(.hidden)
            } else if entries.isEmpty {
                ContentUnavailableView {
                    if !sectionEntries.isEmpty || filters.isActive {
                        Label("No matching articles", systemImage: "line.3.horizontal.decrease.circle")
                    } else if archived {
                        Label("Archive is empty", systemImage: "archivebox")
                    } else {
                        VStack(spacing: 14) {
                            Image("PelicanMark").resizable().scaledToFit().frame(width: 124, height: 112)
                                .accessibilityHidden(true)
                            Text("Room for a good read").font(.title2.bold())
                        }
                    }
                } description: {
                    if filters.isActive { Text("Try changing your filters.") }
                    else if archived { Text("Archived articles appear here.") }
                    else if saved == false {
                        if store.subscriptions.contains(where: { $0.kind == .feed || gmail.hasStoredSession || gmail.account != nil }) {
                            Text("You’re all caught up. New items from your subscriptions will appear here.")
                        } else {
                            Text("Add a feed or Gmail label in Settings → Subscriptions.")
                        }
                    }
                    else { Text("Paste a link or share one from Safari to save it for later.") }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            ForEach(entries) { article in row(article) }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .top, spacing: 0) {
            if active && searching {
                LibrarySearchField(text: $searchText, results: $searchResults, store: store,
                                   articles: allEntries,
                                   placeholder: archived ? "Search Archive" : saved == true ? "Search Saved" : "Search Inbox",
                                   selecting: selecting, close: closeSearch)
            }
        }
        .onChange(of: entries.map(\.id)) { _, visibleIDs in
            if active { selected.formIntersection(visibleIDs) }
        }
        .confirmationDialog("Delete selected articles?", isPresented: $confirmingBulkDelete, titleVisibility: .visible) {
            Button("Delete \(selected.count) articles", role: .destructive) {
                let items = store.articles.filter { selected.contains($0.id) }
                for item in items { stopCopy(item); perform { try store.delete(item.id) } }
                selected.removeAll()
                selecting = false
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, alignment: .trailing) {
            if selecting {
                bulkControls(archived: archived)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 8)
            } else if !archived {
                Button { addingLink = true } label: {
                    Image(systemName: "plus").font(.title2.weight(.semibold))
                        .frame(width: 56, height: 56).libraryGlass(Circle())
                        .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
                }
                .accessibilityLabel("Add link").actionHint("Add link").padding(.trailing, 20).padding(.vertical, 12)
            }
        }
        .refreshable {
            clearedNewsletters.removeAll()
            refreshLocal()
            scheduleNewsletterRefresh()
            await newsletterRefresh?.value
        }
        .toolbar {
            if #available(iOS 26, *) {
                ToolbarItem(placement: .topBarLeading) {
                    libraryTitle(archived: archived, saved: saved)
                }.sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .topBarLeading) {
                    libraryTitle(archived: archived, saved: saved)
                }
            }
            if selecting {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    let all = !entries.isEmpty && selected.count == entries.count
                    Button {
                        if all { selected.removeAll() } else { selected.formUnion(entries.map(\.id)) }
                    } label: {
                        Image(systemName: all ? "checklist.unchecked" : "checklist.checked")
                    }
                    .accessibilityLabel(all ? "Deselect all" : "Select all")
                    .actionHint(all ? "Deselect all" : "Select all")
                    .disabled(entries.isEmpty)
                    Button {
                        selecting = false
                        selected.removeAll()
                    } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("Done").actionHint("Done")
                }
            } else {
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 0) {
                        if !entries.isEmpty || searching {
                            Button { selecting = true } label: {
                                Image(systemName: "checkmark.circle").frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("Select").actionHint("Select")
                            .disabled(entries.isEmpty)
                        }
                        Button {
                            if searching { closeSearch() } else { searching = true }
                        } label: {
                            Image(systemName: searching ? "magnifyingglass.circle.fill" : "magnifyingglass")
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Search").actionHint("Search")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    LibrarySortMenu(order: Binding(
                        get: { store.sortOrder(for: section) },
                        set: { order in perform { try store.setSortOrder(order, for: section) } }
                    ))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Toggle(isOn: $filters.favoritesOnly) {
                            Label("Favorites only (\(filters.favoriteCount(items, now: now)))", systemImage: "star")
                        }
                        Picker("Reading status", selection: $filters.read) {
                            ForEach(LibraryFilters.Read.allCases, id: \.self) { value in
                                Text("\(value.rawValue) (\(filters.readCount(value, items: items, now: now)))").tag(value)
                            }
                        }
                        .pickerStyle(.inline)
                        Menu("Age") {
                            Picker("Age", selection: $filters.age) {
                                ForEach(LibraryFilters.Age.allCases, id: \.self) { value in
                                    Text("\(value.rawValue) (\(filters.ageCount(value, items: items, now: now)))").tag(value)
                                }
                            }
                            .pickerStyle(.inline)
                        }
                        Menu("Sources") {
                            Button("All sources (\(availableSources.reduce(0) { $0 + $1.count }))") { filters.sources.removeAll() }
                            ForEach(availableSources, id: \.source) { entry in
                                Button {
                                    if filters.sources.contains(entry.source) { filters.sources.remove(entry.source) }
                                    else { filters.sources.insert(entry.source) }
                                } label: {
                                    if filters.sources.contains(entry.source) {
                                        Label("\(entry.source) (\(entry.count))", systemImage: "checkmark")
                                    } else { Text("\(entry.source) (\(entry.count))") }
                                }
                                .menuActionDismissBehavior(.disabled)
                            }
                        }

                        tagFilterMenu(items, now: now)
                    } label: { Image(systemName: filters.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") }
                    .accessibilityLabel("Filter articles")
                    .actionHint("Filter articles")
                }
            }
        }
    }

    private func libraryTitle(archived: Bool, saved: Bool?) -> some View {
        HStack(spacing: 7) {
            Image("LibraryIcon").resizable().scaledToFit()
                .frame(width: 28, height: 28).clipShape(RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
            Text(selecting ? "\(selected.count) selected" : archived ? "Archive" : (saved == true ? "Saved" : "Inbox"))
                .font(.title3.bold()).lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func tagFilterMenu(_ items: [LibraryFilters.Item], now: Date) -> some View {
        let options = filters.tagCounts(items, now: now)
        if !options.isEmpty {
            Menu("Tags", systemImage: "tag") {
                Button("All tags") { filters.tags.removeAll() }
                ForEach(options) { entry in
                    Button {
                        if filters.tags.contains(entry.tag) { filters.tags.remove(entry.tag) }
                        else { filters.tags.insert(entry.tag) }
                    } label: {
                        let label = "\(entry.tag.name) (\(entry.count))"
                        if filters.tags.contains(entry.tag) { Label(label, systemImage: "checkmark") }
                        else { Text(label) }
                    }
                }
            }
        }
    }

    private func row(_ article: LibraryArticle) -> some View {
        let title = article.displayTitle
        let priority = store.priority(for: article)
        let tags = store.tags(for: article).sortedByName.map(\.name).joined(separator: ", ")
        let progress = min(1, max(0, article.readingProgress ?? 0))
        return Button {
            if selecting {
                if selected.contains(article.id) { selected.remove(article.id) } else { selected.insert(article.id) }
            } else { open(article) }
        } label: {
            HStack(alignment: .center, spacing: 12) {
                if selecting {
                    Image(systemName: selected.contains(article.id) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected.contains(article.id) ? Color.accentColor : .secondary)
                }
                SourceBadge(source: article.displaySource, icon: store.sourceIcon(for: article))
                VStack(alignment: .leading, spacing: 7) {
                    Text(article.displaySource.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                    Text(title).font(.headline.weight(article.isRead ? .regular : .semibold)).foregroundStyle(.primary)
                    HStack(spacing: 7) {
                        if !article.isRead { Image(systemName: "circle.fill").font(.system(size: 6)).foregroundStyle(Color.accentColor) }
                        if article.isFavorite {
                            Image(systemName: "star.fill").foregroundStyle(.yellow)
                        }
                        PriorityIndicator(priority: priority)
                        Text(shortDate(article.displayDate))
                        if let minutes = article.readingMetadata?.minutes { Text("·"); Text("\(minutes) min") }
                        if !tags.isEmpty {
                            HStack(spacing: 4) {
                                Image(systemName: "tag")
                                Text(tags).truncationMode(.tail)
                            }
                            .layoutPriority(-1)
                        }
                        Spacer(minLength: 4)
                        if !store.isCached(article.id) {
                            Text(status(of: article)).font(.caption2).lineLimit(1).truncationMode(.tail)
                        }
                        Image(systemName: statusSymbol(article))
                            .accessibilityLabel(status(of: article))
                    }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .overlay(alignment: .bottom) {
                    if progress > 0 {
                        GeometryReader { geometry in
                            Capsule().fill(.secondary.opacity(0.12))
                                .overlay(alignment: .leading) {
                                    Capsule().fill(Color.accentColor.opacity(0.75))
                                        .frame(width: geometry.size.width * progress)
                                }
                        }
                        .frame(height: 2)
                        .offset(y: 7)
                        .accessibilityHidden(true)
                    }
                }
            }.padding(.vertical, 18).padding(.horizontal, 16).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(article.displaySource), \(article.isRead ? "Read" : "Unread"), \(status(of: article)), \(priority.label) priority\(article.isFavorite ? ", Favorite" : "")\(tags.isEmpty ? "" : ", Tags: \(tags)")")
        .accessibilityValue(progress > 0 ? "\(Int((progress * 100).rounded()))% read" : "")
        .contextMenu { menu(article) }
        .modifier(ArticleSwipe(
            article: article, cached: store.isCached(article.id), preferences: store.swipePreferences,
            selecting: selecting, inherited: store.inheritedPriority(for: article),
            perform: { action in swipe(action, on: article) },
            setPriority: { level in perform { try store.setPriority(level, for: article.id) } }
        ))
    }

    private func swipe(_ action: LibrarySwipeAction, on article: LibraryArticle) {
        switch action {
        case .toggleRead: perform { try store.toggleRead(article.id) }
        case .archive: toggleArchive(article)
        case .favorite: perform { try store.toggleFavorite(article.id) }
        case .moveToSaved: perform { try store.moveToSaved(article.id) }
        case .delete: stopCopy(article); perform { try store.delete(article.id) }
        case .copyURL: UIPasteboard.general.string = article.sourceURL.absoluteString
        case .openOriginal: browser = BrowserRequest(url: article.sourceURL, articleID: article.id)
        case .offlineCopy: fetchCopy(article)
        case .priority, .none, .sameAsShort: break
        }
    }

    private func shortDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate(Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) ? "MMMd" : "MMMdyyyy")
        return formatter.string(from: date)
    }

    @ViewBuilder
    private func menu(_ article: LibraryArticle) -> some View {
        Button("Select", systemImage: "checkmark.circle") { selecting = true; selected = [article.id] }
        Button(article.isFavorite ? "Remove favorite" : "Favorite", systemImage: article.isFavorite ? "star.slash" : "star") {
            perform { try store.toggleFavorite(article.id) }
        }
        Button("Edit tags", systemImage: "tag") { editingTags = article }
        ItemPriorityMenu(article: article, inherited: store.inheritedPriority(for: article)) { level in
            perform { try store.setPriority(level, for: article.id) }
        }
        if article.newsletterID != nil || article.feedSource != nil {
            Button(article.newsletterID != nil ? "New newsletter rule" : "New feed rule", systemImage: "line.3.horizontal.decrease") {
                rulePresentation = RulePresentation(article: article)
            }
            if let rule = store.matchingRule(for: article) {
                Button("Edit matching rule", systemImage: "pencil") {
                    rulePresentation = RulePresentation(article: article, rule: rule)
                }
            }
        }
        Button(article.isRead ? "Mark unread" : "Mark read", systemImage: article.isRead ? "envelope.badge" : "envelope.open") { perform { try store.toggleRead(article.id) } }
        Button(article.isArchived ? "Unarchive" : "Archive", systemImage: "archivebox") { toggleArchive(article) }
        if !article.isSaved { Button("Move to Saved", systemImage: "bookmark") { perform { try store.moveToSaved(article.id) } } }
        if article.newsletterID == nil {
            Button("Copy URL", systemImage: "doc.on.doc") { UIPasteboard.general.string = article.sourceURL.absoluteString }
            Button("Open original", systemImage: "safari") { browser = BrowserRequest(url: article.sourceURL, articleID: article.id) }
        }
        Menu("Offline copy", systemImage: statusSymbol(article)) {
            Label(status(of: article), systemImage: statusSymbol(article))
            Button(store.isCached(article.id) ? "Refetch offline copy" : "Fetch offline copy", systemImage: "arrow.down.circle") {
                fetchCopy(article)
            }
            if store.isCached(article.id) {
                Button("Clear offline copy", systemImage: "externaldrive.badge.minus") { clearCopy(article) }
            }
        }
        Button("Delete", systemImage: "trash", role: .destructive) { stopCopy(article); perform { try store.delete(article.id) } }
    }

    @ViewBuilder
    private func bulkControls(archived: Bool) -> some View {
        let items = store.articles.filter { selected.contains($0.id) }
        let originals = items.filter { $0.newsletterID == nil }
        if !items.isEmpty {
            VStack(spacing: 2) {
                HStack(spacing: 5) {
                    if items.contains(where: { !$0.isRead }) {
                        ActionIcon(title: "Mark read", symbol: "envelope.open") {
                            for item in items where !item.isRead { perform { try store.toggleRead(item.id) } }
                        }
                    }
                    if items.contains(where: \.isRead) {
                        ActionIcon(title: "Mark unread", symbol: "envelope.badge") {
                            for item in items where item.isRead { perform { try store.toggleRead(item.id) } }
                        }
                    }
                    if items.contains(where: { !$0.isSaved }) {
                        ActionIcon(title: "Move to Saved", symbol: "bookmark") {
                            for item in items where !item.isSaved { perform { try store.moveToSaved(item.id) } }
                        }
                    }
                    ActionIcon(title: archived ? "Unarchive" : "Archive selected",
                               symbol: archived ? "tray.and.arrow.up" : "archivebox") {
                        for item in items { toggleArchive(item) }
                        selected.removeAll()
                    }
                    ActionIcon(title: "Delete", symbol: "trash") { confirmingBulkDelete = true }
                        .foregroundStyle(.red)
                }
                HStack(spacing: 5) {
                    if items.contains(where: { !store.isCached($0.id) }) {
                        ActionIcon(title: "Fetch offline copies", symbol: "arrow.down.circle") {
                            for item in items where !store.isCached(item.id) { fetchCopy(item) }
                        }
                    }
                    ActionIcon(title: "Refetch offline copies", symbol: "arrow.clockwise") {
                        for item in items { fetchCopy(item) }
                    }
                    if items.contains(where: { store.isCached($0.id) }) {
                        ActionIcon(title: "Clear offline copies", symbol: "externaldrive.badge.minus") {
                            for item in items where store.isCached(item.id) { clearCopy(item) }
                        }
                    }
                    if !originals.isEmpty {
                        ActionIcon(title: "Copy URLs", symbol: "doc.on.doc") {
                            UIPasteboard.general.string = originals.map { $0.sourceURL.absoluteString }.joined(separator: "\n")
                        }
                        ActionIcon(title: "Open original", symbol: "safari") {
                            if let only = originals.first, originals.count == 1 {
                                browser = BrowserRequest(url: only.sourceURL, articleID: only.id)
                            } else { choosingOriginal = true }
                        }
                        .confirmationDialog("Open original", isPresented: $choosingOriginal) {
                            ForEach(originals) { item in
                                Button(item.displayTitle) { browser = BrowserRequest(url: item.sourceURL, articleID: item.id) }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            .libraryGlass(RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
    }

    private var settings: some View {
        Form {
            Section("Library") {
                Toggle("Separate Inbox and Saved", isOn: Binding(
                    get: { store.splitInbox },
                    set: { enabled in perform { try store.setSplitInbox(enabled) }; if !enabled && tab == .saved { tab = .inbox } }
                ))
                .accessibilityIdentifier("split-inbox")
                NavigationLink {
                    SubscriptionsView(store: store, gmail: gmail, sync: subscriptionSync, refresh: fetchSubscription)
                } label: {
                    Label("Subscriptions", systemImage: "tray.full")
                }
                NavigationLink {
                    SwipeSettingsView(store: store)
                } label: {
                    Label("Swipe actions", systemImage: "arrow.left.and.right")
                }
                NavigationLink {
                    LibraryTagManager(store: store) { tag in filters.tags.remove(tag) }
                } label: {
                    Label("Tags", systemImage: "tag")
                }
                NavigationLink {
                    NewsletterRulesView(store: store)
                } label: {
                    Label("Rules", systemImage: "flag")
                }
            }
            PublisherWebsitesSection(store: store, refreshToken: browser != nil || addingPublisher) { url in
                browser = BrowserRequest(url: url)
            } addLogin: {
                addingPublisher = true
            } reportError: { error in
                feedback = error.localizedDescription
            }
            Section("Offline storage") {
                LabeledContent("Used", value: ByteCountFormatter.string(
                    fromByteCount: Int64(store.cacheUsageBytes), countStyle: .decimal
                ))
                Stepper(value: Binding(
                    get: { store.cacheLimitBytes / 1_000_000 },
                    set: { mb in perform { try store.setCacheLimit(mb * 1_000_000) } }
                ), in: 50...5000, step: 50) {
                    Text("Hard limit · \(store.cacheLimitBytes / 1_000_000) MB")
                }
                Stepper(value: Binding(
                    get: { store.softLimitBytes / 1_000_000 },
                    set: { mb in perform { try store.setSoftLimit(mb * 1_000_000) } }
                ), in: 50...max(50, store.cacheLimitBytes / 1_000_000), step: 50) {
                    Text("Soft limit · \(store.softLimitBytes / 1_000_000) MB")
                }
                Text("Above the soft limit, Pelican clears media from older archived copies. At the hard limit, it frees more space, keeping text whenever possible.")
                    .font(.footnote).foregroundStyle(.secondary)
                NavigationLink {
                    CacheCleanupView(store: store, stopCopy: stopCopy)
                } label: {
                    Label("One-time cleanup", systemImage: "internaldrive")
                }
                Menu("Clear offline copies", systemImage: "trash") {
                    ForEach(CacheSelection.allCases) { option in
                        Button(option.rawValue, role: .destructive) {
                            for article in store.articles where option.contains(article) {
                                stopCopy(article)
                            }
                            perform { try store.clearSnapshots(option) }
                        }
                    }
                }
            }
            Section {
                Button("Export backup", systemImage: "square.and.arrow.up") {
                    perform {
                        backup = LibraryBackup(data: try store.exportBackup(draining: SharedInbox.appGroup()))
                        exporting = true
                    }
                }
                Button("Restore backup", systemImage: "square.and.arrow.down") {
                    importing = true
                }
                .disabled(!store.articles.isEmpty)
            } header: {
                Text("Library backup")
            } footer: {
                Text("Save your library to a location in Files. Backups include reading status, newsletter titles, and recovery IDs. Restore into an empty library and fetch offline copies again.")
            }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-enable-test-fixtures") {
                testFixtures
            }
            #endif
            Section("Help") {
                Button("Replay tutorial", systemImage: "sparkles") { showTutorial = true }
                    .accessibilityIdentifier("replay-tutorial")
            }
            VersionSection()
        }
        .navigationTitle("Settings")
        .sheet(isPresented: $addingPublisher) {
            PublisherLoginSheet { try store.rememberPublisher($0) }
        }
    }

    #if DEBUG
    private var testFixtures: some View {
        Section("Test fixtures") {
            Button(simulateOffline ? "Simulate reconnect" : "Simulate offline") {
                simulateOffline.toggle()
            }
            .accessibilityIdentifier("simulate-connection")
            Button("Import sample newsletter", systemImage: "envelope.badge") {
                perform {
                    for sample in try NewsletterPrototype.samples() {
                        try store.saveNewsletter(sourceID: sample.sourceID, snapshot: sample.snapshot)
                    }
                    tab = .inbox
                }
            }
            Button("Add sample links offline") {
                simulateOffline = true
                perform {
                    for host in ["first.example.org", "second.example.org"] {
                        try store.saveLink(URL(string: "https://\(host)/story")!)
                    }
                    tab = .inbox
                }
            }
            if let fixture = ProcessInfo.processInfo.environment["PELICAN_FIXTURE_URL"] {
                Button("Add fixture article", systemImage: "link") {
                    addLink(fixture)
                    tab = .inbox
                }
            }
        }
    }
    #endif

    private func open(_ article: LibraryArticle) {
        perform {
            if let snapshot = try store.readSnapshot(for: article.id) {
                if snapshot.mediaRemoved == true && (article.newsletterID == nil || saveNewsletterImages) {
                    fetchCopy(article)
                }
                reader = OpenArticle(id: article.id, displayTitle: article.displayTitle, snapshot: snapshot,
                                     archived: article.isArchived, readingProgress: article.readingProgress ?? 0)
            } else {
                if article.isArchived || article.newsletterID != nil || queue.states[article.id] == nil {
                    fetchCopy(article)
                }
                if case .failed = queue.states[article.id] { feedback = status(of: article) }
                if let failure = newsletterFailures[article.id] { feedback = failure }
            }
        }
    }

    private func statusSymbol(_ article: LibraryArticle) -> String {
        if newsletterTasks[article.id] != nil { return "arrow.triangle.2.circlepath" }
        if newsletterFailures[article.id] != nil { return "exclamationmark.triangle" }
        switch queue.states[article.id] {
        case .failed: return "exclamationmark.triangle"
        case .waitingForConnection: return "wifi.slash"
        case .queued: return "clock"
        case .fetching: return "arrow.triangle.2.circlepath"
        case nil: return store.isCached(article.id) ? "checkmark.circle" : "arrow.down.circle"
        }
    }

    private func status(of article: LibraryArticle) -> String {
        if store.isCached(article.id) {
            if case let .failed(message) = queue.states[article.id] { return "Available offline. Refresh failed. " + message }
            if let message = newsletterFailures[article.id] { return "Available offline. Refresh failed. " + message }
            return "Available offline"
        }
        if article.newsletterID != nil {
            if newsletterTasks[article.id] != nil { return "Fetching" }
            if !hasConnection { return "Waiting for a connection" }
            return newsletterFailures[article.id] ?? "Offline copy unavailable"
        }
        switch queue.states[article.id] {
        case .queued: return "Queued"
        case .waitingForConnection: return "Waiting for a connection"
        case .fetching: return "Fetching"
        case let .failed(message): return message
        case nil: return "Offline copy unavailable"
        }
    }

    private func fetchCopy(_ article: LibraryArticle) {
        guard article.newsletterID != nil else {
            queue.enqueue(article, in: store, allowArchived: true, replacing: store.isCached(article.id))
            return
        }
        newsletterRequests.insert(article.id)
        resumeNewsletterCopies()
    }

    private func resumeNewsletterCopies() {
        guard hasConnection && scenePhase == .active else { return }
        for article in store.articles where newsletterRequests.contains(article.id) {
            guard newsletterTasks.count < 2 else { break }
            if let sourceID = article.newsletterID, newsletterTasks[article.id] == nil {
                fetchNewsletter(sourceID, for: article.id)
            }
        }
    }

    private func fetchNewsletter(_ sourceID: String, for id: UUID) {
        newsletterFailures[id] = nil
        newsletterTasks[id] = Task {
            defer {
                if !Task.isCancelled {
                    newsletterTasks[id] = nil
                    newsletterRequests.remove(id)
                    resumeNewsletterCopies()
                }
            }
            do {
                let item = try await gmail.rehydrate(sourceID: sourceID)
                try Task.checkCancellation()
                try store.store(item.snapshot, for: id, replacing: true)
                scheduleSenderIcons()
                if !store.isCached(id) { newsletterFailures[id] = "The offline storage limit is full." }
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { newsletterFailures[id] = error.localizedDescription }
            }
        }
    }

    private func toggleArchive(_ article: LibraryArticle) {
        perform {
            try store.toggleArchive(article.id)
            if article.isArchived, let updated = store.articles.first(where: { $0.id == article.id }) {
                if updated.newsletterID == nil { queue.enqueue(updated, in: store) }
                else if !store.isCached(updated.id) { fetchCopy(updated) }
            } else {
                stopCopy(article)
            }
        }
    }

    private func stopCopy(_ article: LibraryArticle) {
        queue.remove(article.id)
        newsletterRequests.remove(article.id)
        newsletterTasks.removeValue(forKey: article.id)?.cancel()
        newsletterFailures[article.id] = nil
        if article.newsletterID != nil { clearedNewsletters.insert(article.id) }
    }

    private func clearCopy(_ article: LibraryArticle) {
        stopCopy(article)
        perform { try store.clearSnapshot(article.id) }
    }

    private func saveSnapshot(_ snapshot: PageSnapshot, for articleID: UUID? = nil) throws {
        let existingID = store.articles.first(where: { $0.id == articleID })?.id
        let id = try existingID ?? store.saveLink(snapshot.originalURL)
        guard !store.isCached(id) else { throw LibraryError.offlineCopyExists }
        queue.remove(id)
        try store.store(snapshot, for: id)
    }

    private func submitLink(_ text: String) {
        guard let url = LinkInput.parse(text) else {
            linkError = "Enter an HTTP or HTTPS link."
            return
        }
        do {
            try saveLink(url)
            linkError = nil
            linkText = ""
            addingLink = false
        } catch {
            linkError = error.localizedDescription
        }
    }

    private func addLink(_ text: String) {
        guard let url = LinkInput.parse(text) else {
            feedback = "Copy an HTTP or HTTPS link and try again."
            return
        }
        perform { try saveLink(url) }
    }

    private func saveLink(_ url: URL, restoreArchived: Bool = false) throws {
        let id = try store.saveLink(url)
        if restoreArchived, store.articles.first(where: { $0.id == id })?.isArchived == true {
            try store.moveToSaved(id)
        }
        if let item = store.articles.first(where: { $0.id == id }), !item.isArchived {
            queue.enqueue(item, in: store)
        }
    }

    private func refreshLocal() {
        perform { try store.refreshCacheIndex() }
        if let inbox = try? SharedInbox.appGroup() {
            perform { try store.drain(inbox) }
        }
        queue.enqueueInbox(in: store)
    }

    private func scheduleNewsletterRefresh() {
        guard newsletterRefresh == nil, hasConnection else { return }
        newsletterRefresh = Task {
            defer { if !Task.isCancelled { newsletterRefresh = nil } }
            await refreshNewsletters()
        }
    }

    private func fetchSubscription(_ source: Subscription, days: Int?, scope: FeedClient.Scope) async {
        guard hasConnection else { feedback = "Connect to the internet to fetch this subscription."; return }
        await subscriptionSync.refresh(source, days: days, scope: scope, store: store, gmail: gmail, queue: queue,
                                       excluding: { clearedNewsletters })
        if source.kind == .gmail { scheduleSenderIcons() }
    }

    private func refreshNewsletters() async {
        for source in store.subscriptions {
            guard hasConnection, !Task.isCancelled else { return }
            await fetchSubscription(source, days: 7, scope: .recent)
        }
        // Upgrade only cached entries belonging to the connected account. The seven-day
        // list query still governs all new imports, including after a long absence.
        guard let account = gmail.account else { return }
        guard !Task.isCancelled, hasConnection else { return }
        for article in store.articles where store.needsNewsletterUpgrade(article) {
            guard let sourceID = article.newsletterID,
                  GmailNewsletterID(sourceID: sourceID)?.accountID == account.id,
                  !clearedNewsletters.contains(article.id) else { continue }
            newsletterRequests.insert(article.id)
        }
        resumeNewsletterCopies()
        scheduleSenderIcons()
    }

    private func scheduleSenderIcons() {
        guard saveNewsletterImages, hasConnection,
              scenePhase == .active, let account = gmail.account else { return }
        guard senderIcons == nil else { senderIconsPending = true; return }
        senderIcons = Task {
            defer { if !Task.isCancelled { senderIcons = nil } }
            repeat {
                senderIconsPending = false
                await store.refreshSenderIcons(accountID: account.id, canContinue: {
                    hasConnection && saveNewsletterImages && gmail.account?.id == account.id
                }, lookup: gmail.senderDomain, fetch: { await SenderFavicon.fetch(domain: $0) })
            } while senderIconsPending && !Task.isCancelled
        }
    }

    private func cancelNewsletterWork() {
        senderIcons?.cancel()
        senderIcons = nil
        newsletterRefresh?.cancel()
        newsletterRefresh = nil
        subscriptionSync.cancelAll()
        gmail.cancelRefresh()
        for task in newsletterTasks.values { task.cancel() }
        newsletterTasks.removeAll()
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { feedback = error.localizedDescription }
    }
}

private struct LibraryBackup: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

extension View {
    @ViewBuilder
    func libraryGlass<S: Shape>(_ shape: S) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
        }
    }
}


struct SourceBadge: View {
    let source: String
    let icon: Data?

    private var initials: String {
        let words = source.split(whereSeparator: { $0.isWhitespace }).filter { $0.lowercased() != "the" }
        let letters = words.prefix(2).compactMap(\.first)
        return letters.isEmpty ? String(source.prefix(1)).uppercased() : String(letters).uppercased()
    }

    private var hue: Double {
        let hash = source.lowercased().utf8.reduce(UInt64(5381)) { ($0 &* 33) &+ UInt64($1) }
        return Double(hash % 360) / 360
    }

    var body: some View {
        ZStack {
            if let icon, let image = UIImage(data: icon) {
                RoundedRectangle(cornerRadius: 11).fill(.white)
                Image(uiImage: image).resizable().scaledToFit().padding(7)
            } else {
                RoundedRectangle(cornerRadius: 11).fill(Color(hue: hue, saturation: 0.32, brightness: 0.9))
                Text(initials).lineLimit(1).minimumScaleFactor(0.65)
                    .font(.system(size: initials.count > 1 ? 16 : 19, weight: .bold, design: .rounded))
                    .foregroundStyle(Color(hue: hue, saturation: 0.68, brightness: 0.35))
            }
        }
        .frame(width: 42, height: 42)
        .accessibilityHidden(true)
    }
}
