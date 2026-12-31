import SwiftUI

struct LibrarySearchResults {
    let query: String
    let ids: Set<UUID>
}

struct LibrarySearchField: View {
    @Binding var text: String
    @Binding var results: LibrarySearchResults?
    let store: LibraryStore
    let articles: [LibraryArticle]
    let placeholder: String
    let selecting: Bool
    let close: () -> Void

    @State private var search = LibrarySearch()
    @FocusState private var focused: Bool

    private struct Request: Equatable {
        let query: String
        let ids: [UUID]
        let revision: Int
        let tags: [UUID: Set<LibraryTag>]
    }

    var body: some View {
        let tags = Dictionary(uniqueKeysWithValues: articles.map { ($0.id, store.tags(for: $0)) })
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(placeholder, text: $text)
                    .accessibilityIdentifier("library-search")
                    .focused($focused)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .onSubmit { focused = false }
                if !text.isEmpty {
                    Button("Clear search", systemImage: "xmark.circle.fill") { text = ""; focused = true }
                        .labelStyle(.iconOnly).foregroundStyle(.secondary)
                        .frame(minWidth: 34, minHeight: 44)
                }
            }
            .padding(.leading, 14).padding(.trailing, 6)
            .frame(minHeight: 44)
            .background(.quaternary, in: Capsule())
            Button("Cancel", action: close)
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
        .background(.background)
        .onAppear { focused = true }
        .onChange(of: selecting) { _, active in if active { focused = false } }
        .task(id: Request(query: text, ids: articles.map(\.id), revision: store.snapshotRevision, tags: tags)) {
            let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { results = nil; return }
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            let ids = await search.matches(query, in: articles, directory: store.snapshotDirectory, tags: tags)
            guard !Task.isCancelled else { return }
            results = LibrarySearchResults(query: query, ids: ids)
        }
    }
}
