import SwiftUI

struct ReaderTutorial: View {
    let onFinish: () -> Void

    @State private var step = Step.save
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var headingFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(step.title)
                                .font(.largeTitle.bold())
                                .accessibilityAddTraits(.isHeader)
                                .accessibilityIdentifier("reader-tutorial-title")
                                .accessibilityFocused($headingFocused)
                            Text(step.detail)
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        demo
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.background, in: RoundedRectangle(cornerRadius: 22))
                            .overlay {
                                RoundedRectangle(cornerRadius: 22)
                                    .strokeBorder(.quaternary, lineWidth: 1)
                                    .allowsHitTesting(false)
                            }
                        Label("Tap the highlighted control to continue", systemImage: "hand.tap")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .id(step)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                    .frame(maxWidth: 560)
                }
                .onChange(of: step) { _, current in
                    scroll.scrollTo(current, anchor: .top)
                    headingFocused = true
                }
            }
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private var header: some View {
        VStack(spacing: 4) {
            HStack {
                Label {
                    Text("Pelican walkthrough").font(.subheadline.weight(.semibold))
                } icon: {
                    Image("LibraryIcon")
                        .resizable().scaledToFit()
                        .frame(width: 28, height: 28)
                        .clipShape(.rect(cornerRadius: 6))
                        .accessibilityHidden(true)
                }
                Spacer()
                Button("Skip", action: onFinish)
                    .font(.subheadline.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityIdentifier("reader-tutorial-skip")
            }
            ProgressView(value: Double(step.rawValue + 1), total: Double(Step.allCases.count)) {
                Text("Step \(step.rawValue + 1) of \(Step.allCases.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("reader-tutorial-progress")
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
        .frame(maxWidth: 560)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button {
                move(-1)
            } label: {
                Text("Back").frame(minWidth: 44, minHeight: 44)
            }
            .disabled(step == .save)
            .accessibilityIdentifier("reader-tutorial-back")
            Spacer()
            Button(action: advance) {
                Label(step == .storage ? "Done" : "Next",
                      systemImage: step == .storage ? "checkmark" : "arrow.right")
                    .font(.body.weight(.semibold))
                    .frame(minHeight: 36)
                    .padding(.horizontal, 12)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .accessibilityIdentifier(step == .storage ? "reader-tutorial-done" : "reader-tutorial-next")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .frame(maxWidth: 560)
        .background(alignment: .top) { Divider() }
    }

    private func advance() {
        if step == .storage {
            onFinish()
        } else {
            move(1)
        }
    }

    private func move(_ offset: Int) {
        guard let next = Step(rawValue: step.rawValue + offset) else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            step = next
        }
    }

    @ViewBuilder
    private var demo: some View {
        switch step {
        case .save:
            library {
                sampleRow(title: "The city after dark", detail: "Field Notes · 6 min", icon: "arrow.down.circle")
                Divider()
                HStack {
                    Label("Available offline", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    target("Add link") { icon("plus").frame(width: 56, height: 56) }
                }
            }
        case .find:
            library {
                target("Select, search, sort and filter") {
                    HStack(spacing: 0) {
                        icon("checkmark.circle")
                        icon("magnifyingglass")
                        icon("arrow.up.arrow.down")
                        icon("line.3.horizontal.decrease.circle")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                sampleRow(title: "The city after dark", detail: "Field Notes · 6 min", icon: "star")
                Divider()
                sampleRow(title: "A field guide to fog", detail: "Coastal Dispatch · 8 min", icon: "envelope")
            }
        case .organize:
            library {
                target("Article menu") {
                    sampleRow(title: "A field guide to fog", detail: "Coastal Dispatch · 8 min", icon: "ellipsis.circle")
                        .padding(.horizontal, 8)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Label("Favorite", systemImage: "star")
                    Label("Set priority", systemImage: "flag")
                    Label("Edit tags", systemImage: "tag")
                }
                .font(.subheadline)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
            }
        case .swipe:
            library {
                HStack(spacing: 8) {
                    target("Archive article", fill: Color(red: 0.02, green: 0.42, blue: 0.41)) {
                        Label("Archive", systemImage: "archivebox")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                    }
                    sampleRow(title: "The city after dark", detail: "Field Notes · 6 min", icon: "newspaper")
                }
                Divider()
                Label("Swipe actions", systemImage: "arrow.left.and.right")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        case .subscriptions:
            section("Subscriptions", icon: "tray.full") {
                sampleRow(title: "Coastal Dispatch", detail: "RSS feed", icon: "dot.radiowaves.left.and.right")
                Divider()
                target("Add subscription") { menuLabel("Add subscription", icon: "plus") }
                Text("Refresh now · Fetch history")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .saved:
            library {
                sampleRow(title: "A field guide to fog", detail: "Coastal Dispatch · 8 min", icon: "bookmark")
            } tabs: {
                target("Saved and Archive tabs") {
                    HStack(spacing: 8) {
                        tab("Saved", icon: "bookmark")
                        tab("Archive", icon: "archivebox")
                    }
                    .padding(.horizontal, 8)
                }
            }
        case .reading:
            section("Reader", icon: "doc.text") {
                Text("The city after dark")
                    .font(.title2.bold())
                Text("As the last ferry leaves, the harbor lights begin to look like stars.")
                    .font(.body)
                ProgressView(value: 0.45)
                    .accessibilityLabel("Sample reading progress")
                target("Reader toolbar") {
                    HStack(spacing: 0) {
                        icon("checkmark")
                        icon("envelope.badge")
                        icon("archivebox")
                        icon("doc.richtext")
                    }
                }
                .frame(maxWidth: .infinity)
            }
        case .links:
            section("Link preview", icon: "link") {
                Text("A field guide to fog")
                    .font(.headline)
                Text("coastal.example")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                target("Save, open, copy and share") {
                    HStack(spacing: 0) {
                        icon("tray.and.arrow.down")
                        icon("safari")
                        icon("doc.on.doc")
                        icon("square.and.arrow.up")
                    }
                }
                Text("Swipe up to preview")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case .logins:
            section("Settings", icon: "gearshape") {
                Text("Publisher websites")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                target("Add Login") { menuLabel("Add Login", icon: "plus") }
            }
        case .storage:
            section("Settings", icon: "gearshape") {
                Text("Offline storage").font(.headline)
                Label("One-time cleanup", systemImage: "internaldrive")
                    .font(.subheadline)
                Divider()
                Text("Library backup").font(.headline)
                target("Export backup") { menuLabel("Export backup", icon: "square.and.arrow.up") }
            }
        }
    }

    private func library<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        library(content: content) {
            tab("Archive", icon: "archivebox")
        }
    }

    private func library<Content: View, Tabs: View>(
        @ViewBuilder content: () -> Content, @ViewBuilder tabs: () -> Tabs
    ) -> some View {
        section("Inbox", icon: "tray") {
            content()
            Divider()
            HStack(spacing: 8) {
                tab("Inbox", icon: "tray")
                Spacer(minLength: 0)
                tabs()
                Spacer(minLength: 0)
                tab("Settings", icon: "gearshape")
            }
            .foregroundStyle(.secondary)
        }
    }

    private func section<Content: View>(
        _ title: String, icon: String, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Divider()
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sampleRow(title: String, detail: String, icon: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private func tab(_ label: String, icon: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.body)
            Text(label).font(.caption2).multilineTextAlignment(.center)
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }

    private func menuLabel(_ label: String, icon: String) -> some View {
        Label(label, systemImage: icon)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 10)
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.body.weight(.semibold))
            .frame(minWidth: 44, minHeight: 44)
    }

    private func target<Content: View>(
        _ title: String, fill: Color? = nil, @ViewBuilder content: () -> Content
    ) -> some View {
        Button(action: advance) {
            content()
                .frame(minHeight: 44)
                .background(fill ?? Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 2)
                }
        }
        .buttonStyle(.plain)
        .foregroundStyle(fill == nil ? Color.accentColor : .white)
        .accessibilityLabel(title)
        .accessibilityHint(step == .storage ? "Finishes the walkthrough" : "Continues the walkthrough")
        .accessibilityIdentifier("reader-tutorial-target")
    }

    private enum Step: Int, CaseIterable {
        case save, find, organize, swipe, subscriptions, saved, reading, links, logins, storage

        var title: String {
            switch self {
            case .save: "Save a link"
            case .find: "Find any article"
            case .organize: "Organize articles"
            case .swipe: "Swipe to act"
            case .subscriptions: "Subscriptions"
            case .saved: "Make room in your Inbox"
            case .reading: "Pick up where you left off"
            case .links: "Preview links as you read"
            case .logins: "Sign in to a publisher"
            case .storage: "Make Pelican yours"
            }
        }

        var detail: String {
            switch self {
            case .save:
                "Tap + to paste a URL, or share a page to Pelican from Safari. Wait for Available offline before you disconnect. Links saved offline download when you reconnect."
            case .find:
                "Use the top controls to select articles for bulk actions, search titles and article text, sort, or filter by status, favorites, age, source and tags."
            case .organize:
                "Touch and hold an article to star it, set a priority, edit tags or manage its offline copy. Manage your full tag list in Settings under Tags."
            case .swipe:
                "By default, swipe right to mark read or unread and further right to archive. Swipe left to favorite and further left to set priority. Change any of these in Settings under Swipe actions."
            case .subscriptions:
                "Add a Gmail label or RSS, Atom or JSON feed under Subscriptions. Gmail refresh checks seven days. Use Fetch history for older issues and Rules to assign tags and priorities by newsletter or feed."
            case .saved:
                "Turn on Separate Inbox and Saved in Settings to give saved links and kept issues their own tab. Archive finished reads and unarchive them whenever you like."
            case .reading:
                "Pelican remembers your place in downloaded articles. The bottom controls let you close, mark unread, archive or switch between available copies."
            case .links:
                "Tap a link to save, open, copy or share it. Swipe up on the preview to see more. In the browser, use the bookmark button to save the current page."
            case .logins:
                "In Settings, choose Add Login under Publisher websites. Sign in on the publisher’s website to use that browser session when opening and saving pages."
            case .storage:
                "Manage offline copies under Offline storage. Export a library backup to Files, or restore one into an empty library and fetch copies again."
            }
        }
    }
}
