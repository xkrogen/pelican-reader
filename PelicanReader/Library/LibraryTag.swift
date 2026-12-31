import Foundation

struct LibraryTag: Codable, Identifiable, Hashable, Sendable {
    let name: String

    var id: String {
        name.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    init?(_ name: String) {
        let cleaned = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !cleaned.isEmpty else { return nil }
        self.name = cleaned
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

extension Set<LibraryTag> {
    var sortedByName: [LibraryTag] {
        sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
