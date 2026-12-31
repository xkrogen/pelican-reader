import SwiftUI

struct SubscriptionsView: View {
    let store: LibraryStore
    let gmail: GmailNewsletterService
    let sync: SubscriptionSync
    let refresh: (Subscription, Int?, FeedClient.Scope) async -> Void
    @State private var adding = false
    @State private var path: Subscription?

    var body: some View {
        List {
            Section {
                ForEach(store.subscriptions) { source in
                    Button { path = source } label: {
                        HStack(spacing: 12) {
                            Image(systemName: source.kind == .gmail ? "envelope" : "dot.radiowaves.left.and.right")
                                .frame(width: 26).foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(source.title).font(.headline).lineLimit(2)
                                Text(subtitle(source)).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if sync.active.contains(source.id) { ProgressView() }
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("subscription-\(source.source)")
                }
                Button("Add subscription", systemImage: "plus") { adding = true }
            } footer: {
                Text("New issues arrive in Inbox. Pelican checks the last seven days when you open or refresh the app. Open a subscription to fetch older items.")
            }
            if gmail.hasStoredSession && !store.subscriptions.contains(where: { $0.kind == .gmail }) {
                GmailSettingsSection(accountOnly: gmail)
            }
        }
        .navigationTitle("Subscriptions")
        .navigationDestination(item: $path) { selected in
            if let source = store.subscriptions.first(where: { $0.id == selected.id }) {
                SubscriptionDetail(source: source, store: store, gmail: gmail, sync: sync, refresh: refresh)
            }
        }
        .sheet(isPresented: $adding) {
            NewSubscription(store: store) { source in
                path = source
                Task { await refresh(source, 7, .recent) }
            }
        }
    }

    private func subtitle(_ source: Subscription) -> String {
        if source.kind == .gmail {
            return gmail.hasStoredSession ? "Gmail label" : "Gmail label · Connect Gmail"
        }
        return "Feed · " + (URL(string: source.source)?.host() ?? "")
    }
}

private struct NewSubscription: View {
    let store: LibraryStore
    let added: (Subscription) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var kind = Subscription.Kind.feed
    @State private var label = ""
    @State private var url = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Picker("Type", selection: $kind) {
                    Text("Web feed").tag(Subscription.Kind.feed)
                    Text("Gmail label").tag(Subscription.Kind.gmail)
                }.pickerStyle(.segmented)
                Section {
                    if kind == .feed {
                        TextField("https://example.org/feed", text: $url)
                            .keyboardType(.URL).accessibilityIdentifier("feed-url")
                    } else {
                        TextField("Enter a Gmail label", text: $label).accessibilityIdentifier("new-gmail-label")
                    }
                } header: {
                    Text(kind == .feed ? "Feed URL" : "Gmail label")
                } footer: {
                    Text(kind == .feed ? "Paste an RSS, Atom or JSON Feed URL. Pelican downloads linked articles for offline reading." : "Enter the exact label name. All labels use your connected Google account.")
                }
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Add subscription").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        let source = Subscription(kind: kind, source: kind == .feed ? url : label)
                        do {
                            try store.saveSubscription(source)
                            dismiss()
                            added(source)
                        } catch { self.error = error.localizedDescription }
                    }
                    .disabled((kind == .feed ? url : label).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

private struct SubscriptionDetail: View {
    let source: Subscription
    let store: LibraryStore
    let gmail: GmailNewsletterService
    let sync: SubscriptionSync
    let refresh: (Subscription, Int?, FeedClient.Scope) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var history = false
    @State private var removing = false
    @State private var error: String?

    private var busy: Bool { sync.active.contains(source.id) }

    var body: some View {
        Form {
            if source.kind == .gmail {
                GmailSettingsSection(service: gmail, label: source.source, onSetLabel: { name in
                    var updated = source
                    updated.source = name
                    try store.saveSubscription(updated)
                }, onConnected: {
                    if let current = store.subscriptions.first(where: { $0.id == source.id }) {
                        await refresh(current, 7, .recent)
                    }
                })
            } else {
                Section("Web feed") {
                    Text(source.source).textSelection(.enabled)
                    if let date = source.lastFetched { LabeledContent("Last fetched") { Text(date, style: .relative) } }
                    Button("Refresh now", systemImage: "arrow.clockwise") { Task { await refresh(source, 7, .recent) } }.disabled(busy)
                }
            }
            Section {
                if busy {
                    ProgressView(sync.messages[source.id] ?? "Fetching…")
                    Button("Stop fetching") { sync.cancel(source.id) }
                } else {
                    if let status = sync.messages[source.id] { Text(status).font(.subheadline).foregroundStyle(.secondary) }
                    Button("Fetch history", systemImage: "clock.arrow.circlepath") { history = true }
                        .disabled(source.kind == .gmail && !gmail.hasStoredSession)
                }
            } footer: {
                Text("Fetch older items once. Regular refreshes will still check only the last seven days.")
            }
            Section {
                Button("Remove subscription", role: .destructive) { removing = true }
            } footer: { Text("Imported items stay in your library.") }
        }
        .navigationTitle(source.kind == .gmail ? "Gmail label" : source.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $history) {
            HistoryPicker(source: source) { days in
                Task { await refresh(source, days, .history) }
            }
        }
        .confirmationDialog("Remove this subscription?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove subscription", role: .destructive) {
                do {
                    sync.cancel(source.id)
                    try store.removeSubscription(source.id)
                    dismiss()
                } catch { self.error = error.localizedDescription }
            }
            .accessibilityIdentifier("confirm-remove-subscription")
        }
        .alert("Couldn’t remove subscription", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
    }
}

private struct HistoryPicker: View {
    let source: Subscription
    let fetch: (Int?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var days = "30"
    @State private var all = false
    @State private var confirming = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("All available history", isOn: $all)
                    if !all {
                        HStack {
                            Text("Days to fetch")
                            TextField("Days", text: $days).keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing).accessibilityIdentifier("history-days")
                        }
                    }
                } footer: {
                    Text(source.kind == .gmail ? "Large labels can take a long time. Keep Pelican open while importing." : "Only linked articles still listed by the publisher are available. Feeds may have limited history.")
                }
                Button("Fetch history") { confirming = true }.disabled(!all && (Int(days) ?? 0) <= 0)
                    .accessibilityIdentifier("start-history")
            }
            .navigationTitle("Fetch history").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .confirmationDialog(all ? "Import all available history?" : "Import the last \(days) days?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Import") { dismiss(); fetch(all ? nil : Int(days)) }
            } message: { Text("Older items will be added to Inbox and downloaded for offline reading.") }
        }
    }
}
