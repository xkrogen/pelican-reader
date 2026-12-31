import XCTest

final class GmailImportUITests: XCTestCase {
    func testCanDisconnectAfterRemovingLastLabel() {
        let app = XCUIApplication()
        app.launchArguments = ["-enable-test-fixtures", "-gmail-test-account", "-gmail-test-connected", "-library-test-id", UUID().uuidString]
        app.launch()
        app.tabBars.buttons["Settings"].tap()
        app.buttons["Subscriptions"].tap()
        app.buttons["subscription-newsletters"].tap()
        let remove = app.buttons["Remove subscription"]
        for _ in 0..<3 where !remove.isHittable { app.swipeUp() }
        remove.tap()
        app.buttons.matching(identifier: "confirm-remove-subscription").firstMatch.tap()
        XCTAssertTrue(app.buttons["Add subscription"].waitForExistence(timeout: 5))
        app.buttons["gmail-disconnect"].tap()
        app.buttons.matching(identifier: "confirm-gmail-disconnect").firstMatch.tap()
        XCTAssertTrue(app.buttons["gmail-disconnect"].waitForNonExistence(timeout: 5))
    }

    func testConnectAndImportLabelThenReadAfterRelaunch() {
        let app = XCUIApplication()
        app.launchArguments = ["-enable-test-fixtures", "-gmail-test-account", "-library-test-id", UUID().uuidString]
        app.launch()
        app.tabBars.buttons["Settings"].tap()

        app.buttons["Subscriptions"].tap()
        app.buttons["subscription-newsletters"].tap()
        let label = app.textFields["gmail-label"]
        XCTAssertTrue(label.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Gmail label to scan"].exists)
        label.tap()
        let existing = label.value as? String ?? ""
        label.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count) + "fixture newsletters")
        XCTAssertFalse(app.buttons["gmail-connect"].isEnabled)
        label.typeText("\n")

        app.buttons["gmail-connect"].tap()
        XCTAssertTrue(app.alerts["Connect Gmail?"].waitForExistence(timeout: 5))
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["gmail-connect"].exists)
        app.buttons["gmail-connect"].tap()
        app.alerts.buttons["Continue with Google"].tap()
        XCTAssertTrue(app.staticTexts["Saved 1 newsletter."].waitForExistence(timeout: 10))

        XCTAssertTrue(app.staticTexts["Last fetched"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Gmail label to scan"].exists)
        XCTAssertEqual(label.value as? String, "fixture newsletters")
        app.buttons["gmail-sync-now"].tap()
        XCTAssertTrue(app.staticTexts["Gmail is up to date."].waitForExistence(timeout: 10))
        app.terminate()
        app.launchArguments.append("-gmail-test-connected")
        app.launch()
        app.tabBars.buttons["Inbox"].tap()

        let title = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "From Gmail to Pelican"))
        XCTAssertTrue(title.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(title.count, 1)
        continueAfterFailure = false
        XCTAssertTrue(title.firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 10))
        title.firstMatch.tap()
        let reader = app.webViews.firstMatch
        XCTAssertTrue(reader.waitForExistence(timeout: 20), "The imported newsletter did not open")
        let body = reader.staticTexts.containing(NSPredicate(
            format: "label CONTAINS %@", "A newsletter from the Gmail API fixture."
        )).firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 45), "The reader did not display the saved Gmail body")
        let last = reader.staticTexts["End of dispatches"].firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 10))
        XCTAssertFalse(last.isHittable)
        for _ in 0..<6 where !last.isHittable { reader.swipeUp() }
        XCTAssertTrue(last.isHittable)
        reader.swipeUp()
        app.buttons["reader-archive"].tap()
        app.tabBars.buttons["Archive"].tap()
        XCTAssertTrue(title.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(title.firstMatch.value as? String, "100% read")
        title.firstMatch.tap()
        XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 20))
        app.buttons["reader-close"].tap()
        app.tabBars.buttons["Settings"].tap()
        let split = app.switches["split-inbox"]
        for _ in 0..<4 where !split.isHittable { app.swipeDown() }
        split.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(app.tabBars.buttons["Saved"].waitForExistence(timeout: 5))
        app.tabBars.buttons["Inbox"].tap()
        let empty = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "caught up")).firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Connect Gmail in Settings to receive newsletters here."].exists)
    }
}
