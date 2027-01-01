import XCTest

final class SubscriptionUITests: XCTestCase {
    func testManageTags() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-library-test-id", UUID().uuidString]
        app.launch()
        app.tabBars.buttons["Settings"].tap()
        app.buttons["Tags"].tap()
        XCTAssertTrue(app.staticTexts["No tags yet"].waitForExistence(timeout: 5))
        let name = app.textFields["manager.newTag"]
        name.tap()
        name.typeText("Coastal\n")
        let delete = app.buttons["manager.delete.coastal"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        XCTAssertTrue(app.alerts.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Articles will remain")).firstMatch.exists)
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(delete.exists)
        delete.tap()
        app.alerts.buttons["Delete"].tap()
        XCTAssertTrue(delete.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No tags yet"].exists)
    }

    func testFeedHistoryAndTags() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-library-test-id", UUID().uuidString]
        app.launch()
        app.tabBars.buttons["Settings"].tap()
        app.buttons["Subscriptions"].tap()
        app.buttons["Add subscription"].tap()
        let url = app.textFields["feed-url"]
        url.tap()
        url.typeText("http://127.0.0.1:8765/bulletin.xml")
        app.buttons["Add"].tap()
        XCTAssertTrue(app.staticTexts["Added 1 article."].waitForExistence(timeout: 12))
        app.buttons["Fetch history"].tap()
        app.buttons["start-history"].tap()
        app.buttons["Import"].tap()
        XCTAssertTrue(app.buttons["start-history"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Refresh now"].wait(for: \.isEnabled, toEqual: true, timeout: 10))
        app.tabBars.buttons["Inbox"].tap()
        func row(_ text: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        }
        let old = row("Field Notes: Seabirds")
        let recent = row("Field Notes: Tidal pools")
        XCTAssertTrue(old.waitForExistence(timeout: 10))
        XCTAssertTrue(recent.exists)
        recent.press(forDuration: 0.8)
        app.buttons["Edit tags"].tap()
        let tag = app.textFields["tags.newName"]
        tag.tap()
        tag.typeText("Coastal\n")
        app.buttons["articleTags.save"].tap()
        XCTAssertTrue(row("Coastal").waitForExistence(timeout: 5))
        app.buttons["Filter articles"].tap()
        app.buttons["Tags"].tap()
        app.buttons["Coastal (1)"].tap()
        XCTAssertTrue(app.buttons["Coastal (1)"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(old.waitForNonExistence(timeout: 5))
        XCTAssertTrue(recent.exists)
        app.buttons["Clear filters"].tap()
        XCTAssertTrue(old.waitForExistence(timeout: 5))
        old.press(forDuration: 0.8)
        app.buttons["New feed rule"].tap()
        tag.tap()
        tag.typeText("Nature\n")
        app.buttons["newsletterRuleEditor.save"].tap()
        XCTAssertTrue(row("Nature").waitForExistence(timeout: 5))
        XCTAssertTrue(old.label.contains("Nature"))
        XCTAssertTrue(recent.label.contains("Nature"))

        recent.press(forDuration: 0.8)
        app.buttons["Edit tags"].tap()
        let search = app.textFields["tags.search"]
        search.tap()
        search.typeText("nat")
        XCTAssertTrue(app.buttons["tag.coastal"].waitForNonExistence(timeout: 5))
        let inherited = app.buttons["tag.nature"]
        XCTAssertTrue(inherited.isSelected)
        inherited.tap()
        app.buttons["tags.clearSearch"].tap()
        XCTAssertTrue(app.buttons["tag.coastal"].isSelected)
        XCTAssertFalse(inherited.isSelected)
        app.buttons["articleTags.save"].tap()
        XCTAssertTrue(recent.waitForExistence(timeout: 5))
        XCTAssertTrue(recent.label.contains("Coastal"))
        XCTAssertFalse(recent.label.contains("Nature"))
        XCTAssertTrue(old.label.contains("Nature"))
    }
}
