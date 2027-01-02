import Foundation
import Testing
@testable import PelicanReader

struct TutorialHistoryTests {
    @Test func firstLaunchInterruptedAndCompleted() throws {
        let suite = "TutorialHistoryTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var marker = false
        let history = TutorialHistory(defaults: defaults, readDeviceMarker: { marker }, writeDeviceMarker: { marker = true })
        #expect(history.shouldPresent(existingLibrary: false))
        #expect(history.shouldPresent(existingLibrary: true))
        history.complete()
        #expect(marker)
        #expect(!history.shouldPresent(existingLibrary: false))
        defaults.removePersistentDomain(forName: suite)
        #expect(!history.shouldPresent(existingLibrary: false)) // Reinstall, marker survived.
    }

    @Test func upgradeAndUnavailableKeychain() throws {
        let suite = "TutorialHistoryTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = TutorialHistory(defaults: defaults, readDeviceMarker: { false }, writeDeviceMarker: {})
        #expect(!history.shouldPresent(existingLibrary: true))
        #expect(!history.shouldPresent(existingLibrary: false))
    }

    @Test func testLaunchesAreIsolated() {
        let id = UUID().uuidString
        #expect(TutorialHistory.forLaunch(arguments: ["-library-test-id", id]) == nil)
        let first = TutorialHistory.forLaunch(arguments: ["-library-test-id", id, "-test-tutorial"])
        #expect(first?.shouldPresent(existingLibrary: false) == true)
        first?.complete()
        #expect(TutorialHistory.forLaunch(arguments: ["-library-test-id", id, "-test-tutorial"])?
            .shouldPresent(existingLibrary: false) == false)
        #expect(TutorialHistory.forLaunch(arguments: ["-library-test-id", UUID().uuidString, "-test-tutorial"])?
            .shouldPresent(existingLibrary: false) == true)
    }
}
