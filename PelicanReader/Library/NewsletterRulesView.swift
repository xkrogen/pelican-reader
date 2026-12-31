import SwiftUI

struct NewsletterRulesView: View {
    let store: LibraryStore
    @State private var addingRule = false
    @State private var editingRule: NewsletterRule?
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                if store.priorityRules.isEmpty {
                    Text("Add a rule to set priorities or apply tags to matching newsletters and feed items.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.priorityRules) { rule in
                        Button { editingRule = rule } label: {
                            HStack(spacing: 12) {
                                Image(systemName: rule.priority?.symbol ?? "tag")
                                    .frame(width: 28)
                                    .foregroundStyle(.tint)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(rule.pattern).foregroundStyle(.primary)
                                    Text(ruleSummary(rule))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("newsletterRule.\(rule.id.uuidString)")
                        .swipeActions {
                            Button("Delete", role: .destructive) {
                                do { try store.deleteRule(rule.id) }
                                catch { errorMessage = error.localizedDescription }
                            }
                        }
                    }
                }
                Button { addingRule = true } label: {
                    Label("Add Rule", systemImage: "plus")
                }
                .accessibilityIdentifier("newsletterRules.add")
            } footer: {
                Text("Items get tags from every matching rule. For priority, exact title wins, followed by the longest title prefix, sender address, and sender name. You can override both on individual items.")
            }
        }
        .navigationTitle("Rules")
        .sheet(isPresented: $addingRule) {
            NewsletterRuleEditor(store: store)
        }
        .sheet(item: $editingRule) { rule in
            NewsletterRuleEditor(store: store, rule: rule)
        }
        .alert("Couldn’t Delete Rule", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func ruleSummary(_ rule: NewsletterRule) -> String {
        var parts = [rule.kind.ruleLabel]
        if let priority = rule.priority { parts.append(priority.label) }
        parts.append(contentsOf: (rule.tags ?? []).sortedByName.map(\.name))
        return parts.joined(separator: " · ")
    }
}

struct NewsletterRuleEditor: View {
    let store: LibraryStore
    let article: LibraryArticle?
    private let ruleID: UUID
    private let originalRule: NewsletterRule?
    @Environment(\.dismiss) private var dismiss
    @State private var kind: NewsletterRule.Kind
    @State private var patterns: [NewsletterRule.Kind: String]
    @State private var priority: ReadingPriority?
    @State private var tags: Set<LibraryTag>
    @State private var errorMessage: String?

    init(store: LibraryStore, article: LibraryArticle? = nil, rule: NewsletterRule? = nil) {
        self.store = store
        self.article = article
        self.originalRule = rule
        ruleID = rule?.id ?? UUID()
        let prefix = article.flatMap { NewsletterRule.suggestedPrefix(for: $0.title) }
        let sender = article?.ruleSender ?? ""
        let address = article?.readingMetadata?.senderAddress ?? ""
        let matchingKind = article.flatMap { store.matchingRule(for: $0)?.kind }
        let defaultKind: NewsletterRule.Kind
        if matchingKind == .prefix {
            defaultKind = .exact
        } else if matchingKind == .sender || matchingKind == .address {
            defaultKind = prefix == nil ? .exact : .prefix
        } else {
            defaultKind = prefix != nil ? .prefix :
                (!sender.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .sender : .exact)
        }
        var initialPatterns: [NewsletterRule.Kind: String] = [
            .prefix: prefix ?? article?.title ?? "",
            .exact: article?.title ?? "",
            .sender: sender,
            .address: address
        ]
        if let rule { initialPatterns[rule.kind] = rule.pattern }
        _kind = State(initialValue: rule?.kind ?? (article == nil ? .prefix : defaultKind))
        _patterns = State(initialValue: initialPatterns)
        _priority = State(initialValue: rule?.priority)
        _tags = State(initialValue: rule?.tags ?? [])
    }

    private var pattern: Binding<String> {
        Binding(get: { patterns[kind] ?? "" }, set: { patterns[kind] = $0 })
    }

    private var candidate: NewsletterRule {
        NewsletterRule(id: ruleID, kind: kind,
                       pattern: pattern.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines),
                       priority: priority, tags: tags)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Match", selection: $kind) {
                        ForEach(NewsletterRule.Kind.allCases, id: \.self) { option in
                            Text(option.ruleLabel).tag(option)
                        }
                    }
                    .accessibilityIdentifier("newsletterRuleEditor.kind")
                    TextField(kind.patternPrompt, text: pattern, axis: .vertical)
                        .textInputAutocapitalization(kind == .address ? .never : .sentences)
                        .autocorrectionDisabled(kind == .address)
                        .accessibilityIdentifier("newsletterRuleEditor.pattern")
                } header: {
                    Text("Match newsletters and feed items")
                } footer: {
                    Text(kind.ruleHelp)
                }

                Section {
                    Picker("Priority", selection: $priority) {
                        Text("No priority change").tag(nil as ReadingPriority?)
                        ForEach(ReadingPriority.allCases, id: \.self) { value in
                            Label(value.label, systemImage: value.symbol).tag(Optional(value))
                        }
                    }
                    .accessibilityIdentifier("newsletterRuleEditor.priority")
                }

                TagSelection(available: store.availableTags, selected: $tags)

                Section("Preview") {
                    let rule = candidate
                    let matches = store.articles.filter(rule.matches)
                    let count = matches.count
                    Text("\(count) \(count == 1 ? "item matches" : "items match") across your library. This rule also applies to future items.")
                        .accessibilityIdentifier("newsletterRuleEditor.preview")
                    ForEach(matches.prefix(3)) { issue in
                        Text(issue.title).font(.subheadline).lineLimit(2)
                    }
                    if let article, !rule.pattern.isEmpty, !rule.matches(article) {
                        Text("This rule doesn’t match the selected item.")
                    } else if let article, rule.priority != nil, store.priorityRules.contains(where: {
                        $0.id != ruleID && $0.priority != nil && $0.specificity > rule.specificity && $0.matches(article)
                    }) {
                        Text("A more specific rule sets priority for this item.")
                    }
                    if rule.priority != nil, matches.contains(where: { $0.priorityOverride != nil }) {
                        Text("Items with individual priorities keep them.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(originalRule == nil ? "New Rule" : "Edit Rule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("newsletterRuleEditor.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do {
                            try store.saveRule(candidate)
                            dismiss()
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                    .disabled(candidate.pattern.isEmpty || (priority == nil && tags.isEmpty))
                    .accessibilityIdentifier("newsletterRuleEditor.save")
                }
            }
            .alert("Couldn’t Save Rule", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }
}

private extension NewsletterRule.Kind {
    var ruleLabel: String {
        switch self {
        case .prefix: "Title prefix"
        case .exact: "Exact title"
        case .sender: "Sender name"
        case .address: "Sender address"
        }
    }

    var patternPrompt: String {
        switch self {
        case .prefix: "Title starts with"
        case .exact: "Full title"
        case .sender: "Sender name"
        case .address: "Email address"
        }
    }

    var ruleHelp: String {
        switch self {
        case .prefix: "Enter the part every title starts with. This matches any sender."
        case .exact: "Match the full title from any sender. Use a prefix if the title changes each time."
        case .sender: "Use the newsletter sender name or the feed name."
        case .address: "Match the newsletter sender’s full email address."
        }
    }
}
