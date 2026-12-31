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

    private var options: Set<LibraryTag> { available.union(created).union(selected) }

    var body: some View {
        Section("Tags") {
            ForEach(options.sortedByName) { tag in
                Toggle(isOn: Binding(
                    get: { selected.contains(tag) },
                    set: { enabled in
                        if enabled { selected.insert(tag) }
                        else { selected.remove(tag) }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(tag.name)
                        if automatic.contains(tag) {
                            Text("From a rule").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityIdentifier("tag.\(tag.id)")
            }
            HStack {
                TextField("New tag", text: $name)
                    .accessibilityIdentifier("tags.newName")
                    .submitLabel(.done)
                    .onSubmit(add)
                Button("Add", action: add)
                    .buttonStyle(.borderless)
                    .disabled(LibraryTag(name) == nil)
                    .accessibilityIdentifier("tags.add")
            }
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
        name = ""
    }
}
