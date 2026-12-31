import SwiftUI

struct GmailSettingsSection: View {
    let service: GmailNewsletterService
    let label: String
    let onSetLabel: (String) throws -> Void
    let onConnected: () async -> Void
    @AppStorage("saveNewsletterImages") private var saveImages = true
    @State private var draftLabel: String
    @State private var settingsError: String?
    @State private var confirmsConnect = false
    @State private var confirmsDisconnect = false
    @State private var presentation = GmailPresentationContext()

    init(
        service: GmailNewsletterService,
        label: String,
        onSetLabel: @escaping (String) throws -> Void,
        onConnected: @escaping () async -> Void
    ) {
        self.service = service
        self.label = label
        self.onSetLabel = onSetLabel
        self.onConnected = onConnected
        _draftLabel = State(initialValue: label)
    }

    init(accountOnly service: GmailNewsletterService) {
        self.init(service: service, label: "", onSetLabel: { _ in }, onConnected: {})
    }

    var body: some View {
        Section {
            if service.isConfigured {
                connectionControls
                if service.hasStoredSession && !label.isEmpty {
                    HStack {
                        VStack(alignment: .leading) {
                            Text("Last fetched")
                            if let date = service.lastSuccessfulFetch(label: label) {
                                TimelineView(.everyMinute) { _ in
                                    Text(date, format: .relative(presentation: .named))
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                            } else {
                                Text("No successful fetch recorded").font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button {
                            Task { await onConnected() }
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Sync Gmail now")
                        .actionHint("Refresh newsletters")
                        .disabled(service.isRefreshing || service.isAuthorizing || cleanedLabel != label)
                        .accessibilityIdentifier("gmail-sync-now")
                    }
                }
            } else {
                Text("Gmail setup is required. Configure the Google iOS OAuth client for Pelican Reader, then install the configured build.")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("gmail-setup-required")
            }

            if service.isAuthorizing {
                ProgressView("Updating Gmail connection")
            } else if service.isRefreshing {
                ProgressView("Checking Gmail")
            } else if let status = settingsError ?? (service.hasStoredSession ? nil : service.statusMessage) {
                Text(status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if !label.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Gmail label to scan")
                        .font(.subheadline.weight(.semibold))
                    TextField("Enter a Gmail label", text: $draftLabel)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(saveLabel)
                        .accessibilityLabel("Gmail label to scan")
                        .accessibilityIdentifier("gmail-label")
                        .disabled(service.isRefreshing || service.isAuthorizing)
                    Text("Pelican imports messages from the last seven days with this label.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)

                if cleanedLabel != label {
                    Button("Save label", action: saveLabel)
                        .disabled(cleanedLabel.isEmpty || service.isRefreshing || service.isAuthorizing)
                        .accessibilityIdentifier("gmail-save-label")
                }
            }

            if service.isConfigured {
                Toggle("Save newsletter images offline", isOn: $saveImages)
            }
        } header: {
            Text("Gmail")
        } footer: {
            if service.isConfigured {
                Text("The Gmail connection and image setting apply to all labels. Saving images also fetches site icons from sender domains. Image requests contact external hosts and can signal an email open. Known tracking pixels are blocked. Turning this off keeps existing pictures.")
            }
        }
        .onChange(of: label) { _, value in draftLabel = value }
        .alert("Connect Gmail?", isPresented: $confirmsConnect) {
            Button("Continue with Google", action: connect)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Google grants Gmail read access. Pelican Reader uses it to find this label, download matching newsletters, and restore your saved copies. To save pictures offline, Pelican contacts sender websites for icons and external image hosts, which may reveal that a message was downloaded. Newsletter titles and senders, recovery IDs, and reading status may be included in iPhone backups and in library backups you export through Files.")
        }
        .confirmationDialog("Disconnect Gmail?", isPresented: $confirmsDisconnect, titleVisibility: .visible) {
            Button("Disconnect Gmail", role: .destructive) { Task { await service.disconnect() } }
                .accessibilityIdentifier("confirm-gmail-disconnect")
        } message: {
            Text("This disconnects all Gmail labels. Saved newsletters stay in your library.")
        }
    }

    @ViewBuilder
    private var connectionControls: some View {
        if service.hasStoredSession {
            LabeledContent("Google account", value: service.account?.email ?? "Connected")
            Button("Disconnect Gmail", systemImage: "person.crop.circle.badge.minus", role: .destructive) {
                confirmsDisconnect = true
            }
            .disabled(service.isAuthorizing)
            .accessibilityIdentifier("gmail-disconnect")
        } else {
            Button("Connect Gmail", systemImage: "envelope") {
                confirmsConnect = true
            }
            .disabled(service.isAuthorizing || cleanedLabel != label)
            .accessibilityIdentifier("gmail-connect")
            .background(GmailPresentationAnchor(context: presentation))
        }
    }

    private func connect() {
        settingsError = nil
        guard let controller = presentation.controller, controller.viewIfLoaded?.window != nil else {
            settingsError = GmailAuthorizationError.unavailable.localizedDescription
            return
        }
        Task {
            if await service.connect(presenting: controller) { await onConnected() }
        }
    }

    private var cleanedLabel: String {
        draftLabel.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func saveLabel() {
        guard !service.isRefreshing, !service.isAuthorizing, !cleanedLabel.isEmpty, cleanedLabel != label else { return }
        do {
            try onSetLabel(cleanedLabel)
            settingsError = nil
            if service.hasStoredSession { Task { await onConnected() } }
        } catch {
            settingsError = error.localizedDescription
        }
    }
}

private final class GmailPresentationContext {
    weak var controller: UIViewController?
}

private struct GmailPresentationAnchor: UIViewControllerRepresentable {
    let context: GmailPresentationContext

    func makeUIViewController(context _: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.isUserInteractionEnabled = false
        context.controller = controller
        return controller
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {}
}
