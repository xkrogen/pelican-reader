import Foundation
import XCTest
@testable import PelicanReader

final class SwipePreferencesTests: XCTestCase {
    func testBothDirectionsAndThresholds() {
        func resolve(_ x: CGFloat) -> LibrarySwipeAction {
            SwipeChoice.resolve(x, width: 400, preferences: .defaults).commit
        }
        XCTAssertEqual(resolve(55), .none)
        XCTAssertEqual(resolve(-55), .none)
        XCTAssertEqual(resolve(56), .toggleRead)
        XCTAssertEqual(resolve(-56), .favorite)
        XCTAssertEqual(resolve(191), .toggleRead)
        XCTAssertEqual(resolve(192), .archive)
        XCTAssertEqual(resolve(-192), .priority)
        XCTAssertEqual(SwipeChoice.resolve(225, width: 900, preferences: .defaults).commit, .archive)
    }

    func testSingleActionLongOnlyAndDisabledSlots() {
        var preferences = SwipePreferences(rightShort: .none, rightLong: .favorite,
                                           leftShort: .toggleRead, leftLong: .sameAsShort)
        func resolve(_ x: CGFloat) -> SwipeChoice {
            SwipeChoice.resolve(x, width: 400, preferences: preferences)
        }
        XCTAssertEqual(resolve(100).preview, .favorite)
        XCTAssertEqual(resolve(100).commit, .none)
        XCTAssertEqual(resolve(280).commit, .favorite)
        XCTAssertEqual(resolve(-100).commit, .toggleRead)
        XCTAssertEqual(resolve(-280).commit, .toggleRead)
        preferences.leftLong = .none
        XCTAssertEqual(resolve(-280).commit, .none)
        preferences.leftShort = .none
        XCTAssertEqual(resolve(-100).commit, .none)
    }

    @MainActor
    func testPreferencesPersistAndRoundTripThroughBackup() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func store(_ name: String) throws -> LibraryStore {
            try LibraryStore(metadataDirectory: root.appending(path: name),
                             snapshotDirectory: root.appending(path: "\(name)-snapshots"))
        }
        let original = try store("original")
        XCTAssertEqual(original.swipePreferences, .defaults)
        let preferences = SwipePreferences(rightShort: .none, rightLong: .sameAsShort,
                                           leftShort: .copyURL, leftLong: .delete)
        try original.setSwipePreferences(preferences)
        XCTAssertEqual(try store("original").swipePreferences, preferences)
        let restored = try store("restored")
        try restored.restoreBackup(original.exportBackup())
        XCTAssertEqual(restored.swipePreferences, preferences)
        try restored.setSwipePreferences(.defaults)
        XCTAssertEqual(try store("restored").swipePreferences, .defaults)
    }
}
