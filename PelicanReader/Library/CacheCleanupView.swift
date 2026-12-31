import SwiftUI

struct CacheCleanupView: View {
    let store: LibraryStore
    let stopCopy: (LibraryArticle) -> Void

    @State private var mediaOnly = true
    @State private var days = 30
    @State private var plan: CacheCleanupPlan?
    @State private var planRevision: Int?
    @State private var confirming = false
    @State private var confirmedTargets: [CacheCleanupPlan.Target] = []
    @State private var cleaning = false
    @State private var message: String?

    private var previewValid: Bool {
        plan != nil && planRevision == store.snapshotRevision && !cleaning
    }

    private var targets: [CacheCleanupPlan.Target] {
        guard previewValid, let plan else { return [] }
        return plan.targets(olderThan: days, mediaOnly: mediaOnly)
    }

    var body: some View {
        Form {
            Section {
                Picker("Content", selection: $mediaOnly) {
                    Text("Media only").tag(true)
                    Text("All content").tag(false)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("cleanup-content")
            } footer: {
                Text("Media only keeps the article text. All content clears the offline copy. Your library entries and reading progress stay intact.")
            }
            Section {
                Slider(value: Binding(get: { Double(days) }, set: { days = Int($0) }), in: 0...365, step: 1)
                    .accessibilityLabel("Minimum age in days")
                    .accessibilityValue(ageDescription)
                    .accessibilityIdentifier("cleanup-age-slider")
                Stepper(value: $days, in: 0...365) {
                    Text(ageDescription)
                }
                .accessibilityIdentifier("cleanup-age-stepper")
                HStack {
                    Button("All ages") { days = 0 }
                    Spacer()
                    Button("7 days") { days = 7 }
                    Spacer()
                    Button("14 days") { days = 14 }
                }
                .buttonStyle(.borderless)
            } header: {
                Text("Age of downloaded content")
            } footer: {
                Text("Age starts when you save a link or receive a newsletter. Opening an item resets its age.")
            }
            Section("Preview") {
                if previewValid {
                    LabeledContent("Copies", value: "\(targets.count)")
                    LabeledContent("Estimated savings", value: bytes(targets.reduce(0) { $0 + $1.bytes }))
                        .accessibilityIdentifier("cleanup-preview")
                } else {
                    ProgressView(cleaning ? "Cleaning up…" : "Calculating preview…")
                }
                Button("Clean up", role: .destructive) {
                    confirmedTargets = targets
                    confirming = true
                }
                    .disabled(!previewValid || targets.isEmpty)
                    .accessibilityIdentifier("cleanup-confirm-button")
            }
        }
        .navigationTitle("Clean up downloads")
        .disabled(cleaning)
        .task(id: cleaning ? nil : store.snapshotRevision) {
            guard !cleaning else { return }
            let revision = store.snapshotRevision
            plan = nil
            planRevision = nil
            confirming = false
            let next = await store.cleanupPlan()
            guard !Task.isCancelled, revision == store.snapshotRevision else { return }
            plan = next
            planRevision = revision
        }
        .confirmationDialog("Clean up downloaded content?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Clean up", role: .destructive) {
                guard previewValid else { return }
                let selected = confirmedTargets
                Task { await clean(selected) }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Remove \(mediaOnly ? "media" : "all offline content") from \(confirmedTargets.count) \(confirmedTargets.count == 1 ? "item" : "items")? This saves about \(bytes(confirmedTargets.reduce(0) { $0 + $1.bytes })). Your library entries stay intact.")
        }
        .alert("Clean up downloads", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    private var ageDescription: String {
        days == 0 ? "All ages" : "Older than \(days) \(days == 1 ? "day" : "days")"
    }

    private func bytes(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .decimal)
    }

    @MainActor
    private func clean(_ targets: [CacheCleanupPlan.Target]) async {
        guard previewValid else { return }
        cleaning = true
        defer { cleaning = false }
        do {
            let freed = try await store.applyCleanup(targets, stopCopy: stopCopy)
            message = "Freed \(bytes(freed))."
        } catch {
            message = error.localizedDescription
        }
    }
}
