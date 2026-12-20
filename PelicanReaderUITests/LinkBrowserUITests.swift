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
        let publicLink = app.webViews.links["Public story link"]
        XCTAssertTrue(publicLink.waitForExistence(timeout: 10))
        publicLink.tap()
        XCTAssertTrue(app.staticTexts["Public Harbor Preview"].waitForExistence(timeout: 15))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        XCTAssertTrue(app.staticTexts["Public Harbor Preview"].waitForNonExistence(timeout: 5))

        let protectedLink = app.webViews.links["Protected story link"]
        XCTAssertTrue(protectedLink.waitForExistence(timeout: 5))
        protectedLink.tap()
        let open = app.buttons["Open"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        XCTAssertTrue(app.webViews.staticTexts["The Last Light at Harbor Point"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["Save Offline"].exists)
    }
}
