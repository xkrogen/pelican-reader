import XCTest

final class LinkBrowserUITests: XCTestCase {
    @MainActor
    func testLinkPreviewAndAuthenticatedOpenUseBrowserSession() async throws {
        guard (try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:8765/health")!)) != nil else {
            throw XCTSkip("Start Scripts/fixture_server.py for the link browser test.")
        }
        let trial = UUID().uuidString
        let app = XCUIApplication()
        app.launchArguments = ["-library-test-id", UUID().uuidString, "-enable-test-fixtures"]
        app.launch()
        app.buttons["Add link"].tap()
        let address = app.textFields["URL"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap()
        address.typeText("http://127.0.0.1:8765/session/index?trial=\(trial)")
        app.buttons["Save link"].tap()

        let saved = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                                                       "Fixture Reading List", "Available offline")).firstMatch
        continueAfterFailure = false
        XCTAssertTrue(saved.waitForExistence(timeout: 30))
        saved.tap()
        // The sheet can appear well before WebKit publishes the document's
        // accessibility tree on a cold simulator. Wait for each stage separately.
        let reader = app.webViews.firstMatch
        XCTAssertTrue(reader.waitForExistence(timeout: 20), "The saved reader did not open")
        let publicLink = reader.links["Public story link"]
        XCTAssertTrue(publicLink.waitForExistence(timeout: 45), "The offline document did not expose its links")
        XCTAssertTrue(publicLink.wait(for: \.isHittable, toEqual: true, timeout: 10))
        publicLink.tap()
        XCTAssertTrue(app.staticTexts["Public Harbor Preview"].waitForExistence(timeout: 15))
        let copy = app.buttons["Copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        copy.tap()
        XCTAssertTrue(app.staticTexts["Link copied"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Public Harbor Preview"].waitForNonExistence(timeout: 5))

        let protectedLink = reader.links["Protected story link"]
        XCTAssertTrue(protectedLink.wait(for: \.isHittable, toEqual: true, timeout: 10))
        protectedLink.tap()
        let open = app.buttons["Open"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        app.buttons["Swipe up to preview"].tap()
        let protectedBody = app.webViews.staticTexts["The Last Light at Harbor Point"].firstMatch
        XCTAssertTrue(protectedBody.waitForExistence(timeout: 35))
        open.tap()
        XCTAssertTrue(app.navigationBars["Browser"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.webViews.staticTexts["The Last Light at Harbor Point"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["Save Offline"].exists)
    }
}
