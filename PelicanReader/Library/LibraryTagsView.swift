import SwiftUI

struct LibraryTagsView: View {
    let store: LibraryStore
    let article: LibraryArticle
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<LibraryTag>
    @State private var errorMessage: String?
    private let initialTags: Set<LibraryTag>

    init(store: LibraryStore, article: LibraryArticle) {
        self.store = store
        self.article = article
        let tags = store.tags(for: article)
        initialTags = tags
        _selected = State(initialValue: tags)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(article.displayTitle).foregroundStyle(.secondary)
                }
                TagSelection(available: store.availableTags, automatic: store.automaticTags(for: article),
                             selected: $selected)
            }
            .navigationTitle("Edit Tags")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do {
                            try store.changeTags(for: article.id, adding: selected.subtracting(initialTags),
                                                 removing: initialTags.subtracting(selected))
                            dismiss()
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                    .accessibilityIdentifier("articleTags.save")
                }
            }
            .alert("Couldn’t Save Tags", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }
}

struct TagSelection: View {
    let available: Set<LibraryTag>
    var automatic: Set<LibraryTag> = []
    @Binding var selected: Set<LibraryTag>
    @State private var created: Set<LibraryTag> = []
    @State private var name = ""
    @State private var search = ""
    @State private var firstVisibleTag: String?
    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 44

    private var options: Set<LibraryTag> { available.union(created).union(selected) }

    var body: some View {
        let matches = filteredOptions
        Section(options.isEmpty ? "Tags" : "Tags · \(selected.count) of \(options.count) selected") {
            if !options.isEmpty {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search tags", text: $search)
                        .accessibilityIdentifier("tags.search")
                        .autocorrectionDisabled()
                        .frame(minHeight: 44)
                    if !search.isEmpty {
                        Button {
                            search = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Clear search")
                        .accessibilityIdentifier("tags.clearSearch")
                    }
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))

                if matches.isEmpty {
                    Text("No matching tags")
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(matches) { tag in
                                Button {
                                    if selected.contains(tag) { selected.remove(tag) }
                                    else { selected.insert(tag) }
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: selected.contains(tag) ? "checkmark.square.fill" : "square")
                                            .foregroundStyle(selected.contains(tag) ? Color.accentColor : Color.secondary)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(tag.name)
                                            if automatic.contains(tag) {
                                                Text("From a rule").font(.caption).foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: max(44, rowHeight), alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("tag.\(tag.id)")
                                .accessibilityAddTraits(selected.contains(tag) ? .isSelected : [])
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollPosition(id: $firstVisibleTag)
                    .frame(height: max(44, rowHeight) * CGFloat(min(matches.count, 5)))
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                    .accessibilityIdentifier("tags.choices")
                }
            }
            HStack {
                TextField("New tag", text: $name)
                    .accessibilityIdentifier("tags.newName")
                    .frame(minHeight: 44)
                    .submitLabel(.done)
                    .onSubmit(add)
                Button("Add", action: add)
                    .buttonStyle(.borderless)
                    .disabled(LibraryTag(name) == nil)
                    .accessibilityIdentifier("tags.add")
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
        }
    }

    private var filteredOptions: [LibraryTag] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return options.sortedByName }
        return options.sortedByName.filter {
            $0.name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    private func add() {
        guard let tag = LibraryTag(name) else { return }
        if let existing = options.first(where: { $0 == tag }) {
            selected.insert(existing)
        } else {
            created.insert(tag)
            selected.insert(tag)
        }
        search = ""
        firstVisibleTag = tag.id
        name = ""
    }
}


struct LibraryTagManager: View {
    let store: LibraryStore
    let onDelete: (LibraryTag) -> Void
    @State private var name = ""
    @State private var deleting: LibraryTag?
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section("New tag") {
                HStack {
                    TextField("New tag", text: $name)
                        .accessibilityIdentifier("manager.newTag")
                        .submitLabel(.done)
                        .onSubmit(add)
                    Button("Add", action: add)
                        .disabled(LibraryTag(name) == nil)
                        .accessibilityIdentifier("manager.addTag")
                }
            }
            Section("Tags") {
                if store.availableTags.isEmpty {
                    Text("No tags yet").foregroundStyle(.secondary)
                }
                ForEach(store.availableTags.sortedByName) { tag in
                    HStack {
                        Text(tag.name)
                        Spacer()
                        Button(role: .destructive) { deleting = tag } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Delete \(tag.name)")
                        .accessibilityIdentifier("manager.delete.\(tag.id)")
                    }
                }
            }
        }
        .navigationTitle("Tags")
        .alert("Delete tag?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { tag in
            Button("Delete", role: .destructive) {
                do {
                    try store.deleteTag(tag)
                    onDelete(tag)
                } catch { errorMessage = error.localizedDescription }
                deleting = nil
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: { tag in
            Text("Delete \(tag.name)? Articles will remain. This tag will be removed from rules, and rules with no remaining actions will be deleted.")
        }
        .alert("Couldn’t Update Tags", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private func add() {
        guard let tag = LibraryTag(name) else { return }
        do {
            try store.addTag(tag)
            name = ""
        } catch { errorMessage = error.localizedDescription }
    }
}
