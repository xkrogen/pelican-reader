import Foundation

enum LinkInput {
    static func parse(_ string: String) -> URL? {
        let text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(where: \.isWhitespace),
              let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              ["https", "http"].contains(scheme), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else {
            return nil
        }
        return url
    }
}

struct QueuedLink: Codable {
    let id: UUID
    let url: URL

    init(url: URL) {
        id = UUID()
        self.url = url
    }
}

struct SharedInbox {
    let directory: URL

    static func appGroup() throws -> SharedInbox {
        guard let identifier = Bundle.main.object(forInfoDictionaryKey: "PelicanAppGroup") as? String,
              let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: identifier
              ) else {
            throw InboxError.containerUnavailable
        }
        return SharedInbox(directory: container.appending(path: "PendingLinks", directoryHint: .isDirectory))
    }

    func enqueue(_ entry: QueuedLink) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(entry).write(to: file(for: entry.id), options: .atomic)
    }

    func pendingFiles() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) else { return [] }
        return try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ).filter { $0.pathExtension == "json" }
    }

    func read(_ file: URL) throws -> QueuedLink {
        let entry = try JSONDecoder().decode(QueuedLink.self, from: Data(contentsOf: file))
        guard file.lastPathComponent == self.file(for: entry.id).lastPathComponent,
              LinkInput.parse(entry.url.absoluteString) != nil else {
            throw InboxError.invalidEntry
        }
        return entry
    }

    private func file(for id: UUID) -> URL {
        directory.appending(path: id.uuidString).appendingPathExtension("json")
    }
}

enum InboxError: LocalizedError {
    case containerUnavailable
    case invalidEntry

    var errorDescription: String? {
        switch self {
        case .containerUnavailable:
            "The Pelican Reader shared inbox is unavailable on this installation."
        case .invalidEntry:
            "A pending share does not contain a valid web link."
        }
    }
}
