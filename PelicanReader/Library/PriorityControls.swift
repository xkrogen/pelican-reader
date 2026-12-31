import SwiftUI

extension ReadingPriority {
    var label: String {
        switch self {
        case .p1: "P1 · Highest"
        case .p2: "P2 · High"
        case .p3: "P3 · Normal"
        case .p4: "P4 · Low"
        case .p5: "P5 · Lowest"
        }
    }

    var symbol: String {
        switch self {
        case .p1: "chevron.up.2"
        case .p2: "chevron.up"
        case .p3: "minus"
        case .p4: "chevron.down"
        case .p5: "chevron.down.2"
        }
    }
}

struct PriorityIndicator: View {
    let priority: ReadingPriority

    var body: some View {
        if priority != .p3 {
            Image(systemName: priority.symbol)
                .font(.caption2.weight(.bold))
                .foregroundStyle(priority.rawValue < 3 ? Color.orange : Color.secondary)
                .accessibilityHidden(true)
        }
    }
}

struct LibrarySortMenu: View {
    @Binding var order: LibrarySort

    var body: some View {
        Menu {
            Picker("Sort by", selection: $order) {
                Label("Recency", systemImage: "clock").tag(LibrarySort.recency)
                Label("Priority", systemImage: "chevron.up.2").tag(LibrarySort.priority)
                Label("Title", systemImage: "textformat").tag(LibrarySort.title)
                Label("Source", systemImage: "globe").tag(LibrarySort.source)
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .accessibilityLabel("Sort articles")
        .accessibilityValue(order.rawValue.capitalized)
        .actionHint("Sort articles")
    }
}

struct ItemPriorityMenu: View {
    let article: LibraryArticle
    let inherited: ReadingPriority
    let onChange: (ReadingPriority?) -> Void

    var body: some View {
        Menu {
            Picker("Item priority", selection: Binding(
                get: { article.priorityOverride }, set: onChange
            )) {
                Text(article.newsletterID == nil && article.feedSource == nil ? "Use default (P3)" : "Automatic (P\(inherited.rawValue))")
                    .tag(nil as ReadingPriority?)
                ForEach(ReadingPriority.allCases, id: \.self) { level in
                    Label(level.label, systemImage: level.symbol).tag(Optional(level))
                }
            }
        } label: {
            Label("Item priority", systemImage: "flag")
        }
    }
}

struct RulePresentation: Identifiable {
    let id = UUID()
    let article: LibraryArticle
    var rule: NewsletterRule?
}
