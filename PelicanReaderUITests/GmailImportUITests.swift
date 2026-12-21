import XCTest

final class GmailImportUITests: XCTestCase {
    func testConnectAndImportLabelThenReadAfterRelaunch() {
        let app = XCUIApplication()
        app.launchArguments = ["-enable-test-fixtures", "-gmail-test-account", "-library-test-id", UUID().uuidString]
        app.launch()
        app.tabBars.buttons["Settings"].tap()

        let label = app.textFields["gmail-label"]
        XCTAssertTrue(label.waitForExistence(timeout: 10))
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

        app.buttons["gmail-sync-now"].tap()
        XCTAssertTrue(app.staticTexts["Gmail is up to date."].waitForExistence(timeout: 10))
        app.terminate()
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
    }
}
