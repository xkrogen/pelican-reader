import SwiftUI
import UIKit

struct SwipeChoice: Equatable {
    let preview: LibrarySwipeAction
    let commit: LibrarySwipeAction

    static func resolve(_ distance: CGFloat, width: CGFloat, preferences: SwipePreferences) -> Self {
        let short = distance > 0 ? preferences.rightShort : preferences.leftShort
        let long = distance > 0 ? preferences.rightLong : preferences.leftLong
        let far = abs(distance) >= min(220, max(112, width * 0.48))
        let action = far && long != .sameAsShort ? long : short
        let preview = !far && short == .none && long != .sameAsShort ? long : action
        return Self(preview: preview, commit: abs(distance) >= 56 ? action : .none)
    }
}

private struct HorizontalPan: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let changed: (CGFloat, UIGestureRecognizer.State) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: nil)
            return abs(velocity.x) > 1.3 * abs(velocity.y)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            (other.view as? UIScrollView)?.panGestureRecognizer === other
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        pan.isEnabled = enabled
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
        pan.isEnabled = enabled
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        changed(pan.translation(in: nil).x, pan.state)
    }
}

private extension LibrarySwipeAction {
    func available(for article: LibraryArticle) -> Bool {
        switch self {
        case .none, .sameAsShort: false
        case .copyURL, .openOriginal: article.newsletterID == nil
        case .moveToSaved: !article.isSaved
        default: true
        }
    }

    func appearance(for article: LibraryArticle, cached: Bool) -> (title: String, symbol: String, color: Color) {
        // Keep white labels legible even when the system tint brightens in dark mode.
        let blue = Color(red: 0.02, green: 0.38, blue: 0.79)
        let amber = Color(red: 0.72, green: 0.32, blue: 0.02)
        let teal = Color(red: 0.02, green: 0.42, blue: 0.41)
        return switch self {
        case .toggleRead:
            article.isRead ? ("Unread", "envelope.badge", blue) : ("Read", "envelope.open", blue)
        case .archive:
            article.isArchived ? ("Unarchive", "tray.and.arrow.up", teal) : ("Archive", "archivebox", teal)
        case .favorite:
            article.isFavorite ? ("Unfavorite", "star.slash", amber) : ("Favorite", "star.fill", amber)
        case .priority: ("Priority", "flag.fill", .indigo)
        case .moveToSaved: ("Save", "bookmark.fill", teal)
        case .delete: ("Delete", "trash", Color(red: 0.79, green: 0.14, blue: 0.17))
        case .copyURL: ("Copy URL", "doc.on.doc", blue)
        case .openOriginal: ("Open", "safari", blue)
        case .offlineCopy: (cached ? "Refetch" : "Download", "arrow.down.circle", teal)
        case .none, .sameAsShort: ("Cancel", "xmark", .gray)
        }
    }
}

struct ArticleSwipe: ViewModifier {
    let article: LibraryArticle
    let cached: Bool
    let preferences: SwipePreferences
    let selecting: Bool
    let inherited: ReadingPriority
    let perform: (LibrarySwipeAction) -> Void
    let setPriority: (ReadingPriority?) -> Void

    @State private var width: CGFloat = 0
    @State private var distance: CGFloat = 0
    @State private var changingPriority = false
    @State private var deleting = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var actions: [LibrarySwipeAction] {
        let configured = [preferences.leftShort, preferences.leftLong, preferences.rightShort, preferences.rightLong]
        return LibrarySwipeAction.allCases.filter { configured.contains($0) && $0.available(for: article) }
    }

    private func run(_ action: LibrarySwipeAction) {
        guard !selecting, action.available(for: article) else { return }
        switch action {
        case .priority: changingPriority = true
        case .delete: deleting = true
        default: perform(action)
        }
    }

    private func drag(_ x: CGFloat, state: UIGestureRecognizer.State) {
        let short = x > 0 ? preferences.rightShort : preferences.leftShort
        let long = x > 0 ? preferences.rightLong : preferences.leftLong
        let enabled = short.available(for: article) || long.available(for: article)
        let choice = SwipeChoice.resolve(x, width: width, preferences: preferences)
        switch state {
        case .began, .changed:
            let previous = SwipeChoice.resolve(distance, width: width, preferences: preferences)
            if choice.commit != previous.commit && choice.commit.available(for: article) {
                UISelectionFeedbackGenerator().selectionChanged()
            }
            distance = enabled ? min(width, max(-width, x)) : 0
        default:
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { distance = 0 }
            if state == .ended { run(choice.commit) }
        }
    }

    private var reveal: some View {
        let choice = SwipeChoice.resolve(distance, width: width, preferences: preferences)
        let action = choice.preview.available(for: article) ? choice.preview : LibrarySwipeAction.none
        let info = action.appearance(for: article, cached: cached)
        let armed = choice.commit.available(for: article)
        return ZStack {
            info.color
            VStack(spacing: 4) {
                Image(systemName: info.symbol).font(.title3.weight(.semibold))
                Text(info.title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(.horizontal, 3)
            .foregroundStyle(.white)
            .opacity(armed ? 1 : 0.65)
        }
        .frame(width: abs(distance))
        .clipped()
        .accessibilityHidden(true)
    }

    func body(content: Content) -> some View {
        content
            .offset(x: distance)
            .background(alignment: distance > 0 ? .leading : .trailing) {
                if distance != 0 {
                    reveal.transition(.move(edge: distance > 0 ? .leading : .trailing))
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .gesture(HorizontalPan(enabled: !selecting && !actions.isEmpty, changed: drag))
            .onDisappear { distance = 0 }
            .accessibilityActions {
                if !selecting {
                    ForEach(actions, id: \.self) { action in
                        Button(action.appearance(for: article, cached: cached).title) { run(action) }
                    }
                }
            }
            .confirmationDialog("Change priority", isPresented: $changingPriority, titleVisibility: .visible) {
                Button(article.newsletterID == nil && article.feedSource == nil ? "Use default (P3)" : "Automatic (P\(inherited.rawValue))") { setPriority(nil) }
                ForEach(ReadingPriority.allCases, id: \.self) { level in
                    Button(level.label) { setPriority(level) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if let level = article.priorityOverride {
                    Text("Currently \(level.label)")
                } else {
                    Text("Currently automatic · P\(inherited.rawValue)")
                }
            }
            .confirmationDialog("Delete this item?", isPresented: $deleting, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { perform(.delete) }
                Button("Cancel", role: .cancel) {}
            }
            .listRowInsets(EdgeInsets())
    }
}
