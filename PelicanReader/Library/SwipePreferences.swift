import SwiftUI

enum LibrarySwipeAction: String, Codable, CaseIterable {
    case none, sameAsShort, toggleRead, archive, favorite, priority, moveToSaved, delete, copyURL, openOriginal, offlineCopy

    var title: String {
        switch self {
        case .none: "None"
        case .sameAsShort: "Same as short swipe"
        case .toggleRead: "Toggle read status"
        case .archive: "Archive"
        case .favorite: "Toggle favorite"
        case .priority: "Set priority"
        case .moveToSaved: "Move to Saved"
        case .delete: "Delete"
        case .copyURL: "Copy URL"
        case .openOriginal: "Open original"
        case .offlineCopy: "Offline copy"
        }
    }
}

struct SwipePreferences: Codable, Equatable {
    var rightShort: LibrarySwipeAction
    var rightLong: LibrarySwipeAction
    var leftShort: LibrarySwipeAction
    var leftLong: LibrarySwipeAction

    static let defaults = SwipePreferences(rightShort: .toggleRead, rightLong: .archive,
                                           leftShort: .favorite, leftLong: .priority)
}

struct SwipeSettingsView: View {
    let store: LibraryStore
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                Text("Swipe a row and release to act. Keep swiping about halfway across for the long action. Slide back to cancel.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Section("Swipe right") {
                actionPicker("Short swipe", keyPath: \.rightShort, long: false)
                    .accessibilityIdentifier("swipe.rightShort")
                actionPicker("Long swipe", keyPath: \.rightLong, long: true)
                    .accessibilityIdentifier("swipe.rightLong")
            }
            Section("Swipe left") {
                actionPicker("Short swipe", keyPath: \.leftShort, long: false)
                    .accessibilityIdentifier("swipe.leftShort")
                actionPicker("Long swipe", keyPath: \.leftLong, long: true)
                    .accessibilityIdentifier("swipe.leftLong")
            }
            Section {
                Button("Reset to defaults") { save(.defaults) }
            } footer: {
                Text("Choose Same as short swipe to use one action at both distances. Copy URL and Open original work on web links. Move to Saved works on newsletters you haven’t saved yet.")
            }
        }
        .navigationTitle("Swipe actions")
        .alert("Could not save swipe actions", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private func actionPicker(_ label: String, keyPath: WritableKeyPath<SwipePreferences, LibrarySwipeAction>, long: Bool) -> some View {
        Picker(label, selection: Binding(
            get: { store.swipePreferences[keyPath: keyPath] },
            set: { action in
                var preferences = store.swipePreferences
                preferences[keyPath: keyPath] = action
                save(preferences)
            }
        )) {
            ForEach(LibrarySwipeAction.allCases.filter { long || $0 != .sameAsShort }, id: \.self) { action in
                Text(action.title).tag(action)
            }
        }
    }

    private func save(_ preferences: SwipePreferences) {
        do { try store.setSwipePreferences(preferences) }
        catch { self.error = error.localizedDescription }
    }
}
