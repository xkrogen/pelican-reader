import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didStart else { return }
        didStart = true
        Task {
            do {
                let url = try await sharedURL()
                try SharedInbox.appGroup().enqueue(QueuedLink(url: url))
                extensionContext?.completeRequest(returningItems: [])
            } catch {
                let alert = UIAlertController(
                    title: "Couldn’t save link",
                    message: error.localizedDescription,
                    preferredStyle: .alert
                )
                let context = extensionContext
                alert.addAction(UIAlertAction(title: "Done", style: .default) { _ in
                    context?.cancelRequest(withError: error)
                })
                present(alert, animated: true)
            }
        }
    }

    private var didStart = false

    private func sharedURL() async throws -> URL {
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        for type in [UTType.url, .plainText] {
            for provider in providers where provider.hasItemConformingToTypeIdentifier(type.identifier) {
                let text = try? await withCheckedThrowingContinuation {
                    (continuation: CheckedContinuation<String?, any Error>) in
                    provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, error in
                        if let error {
                            continuation.resume(throwing: error)
                            return
                        }
                        let text = (item as? URL)?.absoluteString
                            ?? (item as? String)
                            ?? (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
                        continuation.resume(returning: text)
                    }
                }
                if let text, let url = LinkInput.parse(text) { return url }
            }
        }
        throw InboxError.invalidEntry
    }
}
