import SwiftUI

@main
struct PelicanReaderApp: App {
    var body: some Scene {
        WindowGroup {
            LibraryView()
                .onOpenURL { _ = GmailNewsletterService.handleOpenURL($0) }
        }
    }
}
