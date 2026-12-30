import XCTest

final class PelicanReaderUITests: XCTestCase {
    func testArchiveAndReadGesturesSurviveRelaunch() throws {
        let app = isolatedApp()
        app.launchArguments.append("-enable-test-fixtures")
        app.launch()
        importNewsletter(in: app)

        let article = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "The Pelican Post")).firstMatch
        XCTAssertTrue(article.waitForExistence(timeout: 5))
        XCTAssertTrue(article.label.contains("Unread"))
        dragRow(article, right: true, fraction: 0.27)
        XCTAssertFalse(article.label.contains("Unread"))
        dragRow(article, right: true, fraction: 0.27)
        XCTAssertTrue(article.label.contains("Unread"))

        dragRow(article, right: true, fraction: 0.68)
        XCTAssertTrue(article.waitForNonExistence(timeout: 5))
        app.tabBars.buttons["Archive"].tap()
        XCTAssertTrue(article.waitForExistence(timeout: 5))

        app.terminate()
        app.launch()
        app.tabBars.buttons["Archive"].tap()
        XCTAssertTrue(article.waitForExistence(timeout: 5))
        dragRow(article, right: true, fraction: 0.68)
        XCTAssertTrue(article.waitForNonExistence(timeout: 5))
        app.tabBars.buttons["Inbox"].tap()
        XCTAssertTrue(article.waitForExistence(timeout: 5))
    }

    func testFavoriteAndPrioritySwipes() throws {
        let app = isolatedApp()
        app.launchArguments.append("-enable-test-fixtures")
        app.launch()
        importNewsletter(in: app)
        let article = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "The Pelican Post")).firstMatch
        XCTAssertTrue(article.waitForExistence(timeout: 5))

        dragRow(article, right: false, fraction: 0.27)
        XCTAssertTrue(article.label.contains("Favorite"))
        dragRow(article, right: false, fraction: 0.27)
        XCTAssertFalse(article.label.contains("Favorite"))

        dragRow(article, right: false, fraction: 0.68)
        XCTAssertTrue(app.buttons["P2 · High"].waitForExistence(timeout: 5))
        app.buttons["P2 · High"].tap()
        XCTAssertTrue(article.waitForExistence(timeout: 5))
        XCTAssertTrue(article.label.contains("P2 · High"))

        dragRow(article, right: false, fraction: 0.68)
        let option = app.buttons["P1 · Highest"]
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        if app.buttons["Cancel"].exists {
            app.buttons["Cancel"].tap()
        } else {
            // A compact popover omits Cancel and dismisses on an outside tap.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.8)).tap()
        }
        XCTAssertTrue(option.waitForNonExistence(timeout: 3))
        XCTAssertTrue(article.label.contains("P2 · High"))

        dragRow(article, right: true, points: 35)
        dragRow(article, right: false, points: 35)
        XCTAssertTrue(article.label.contains("Unread"))
        XCTAssertFalse(article.label.contains("Favorite"))
        XCTAssertTrue(article.label.contains("P2 · High"))
    }

    func testCustomSwipeSettingsSurviveRelaunch() throws {
        let app = isolatedApp()
        app.launchArguments.append("-enable-test-fixtures")
        app.launch()
        importNewsletter(in: app)
        app.tabBars.buttons["Settings"].tap()
        let settings = app.buttons["Swipe actions"]
        if !settings.isHittable { app.swipeDown() }
        settings.tap()
        app.buttons["swipe.rightShort"].tap()
        app.buttons["Toggle favorite"].tap()
        app.buttons["swipe.rightLong"].tap()
        app.buttons["Same as short swipe"].tap()
        app.terminate()
        app.launch()
        let article = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "The Pelican Post")).firstMatch
        XCTAssertTrue(article.waitForExistence(timeout: 5))
        dragRow(article, right: true, fraction: 0.27)
        XCTAssertTrue(article.label.contains("Favorite"))
        dragRow(article, right: true, fraction: 0.68)
        XCTAssertFalse(article.label.contains("Favorite"))
        XCTAssertTrue(article.label.contains("Unread"))
    }

    func testSplitInboxMoveAndFilter() throws {
        let app = isolatedApp()
        app.launchArguments.append("-enable-test-fixtures")
        app.launch()
        importNewsletter(in: app)
        app.tabBars.buttons["Settings"].tap()
        let split = app.switches["split-inbox"]
        for _ in 0..<4 where !split.isHittable { app.swipeDown() }
        XCTAssertTrue(split.waitForExistence(timeout: 5))
        split.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(app.tabBars.buttons["Saved"].waitForExistence(timeout: 4))
        app.tabBars.buttons["Inbox"].tap()
        let article = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "The Pelican Post")).firstMatch
        XCTAssertTrue(article.waitForExistence(timeout: 5))
        app.buttons["Select"].tap()
        article.tap()
        app.buttons["Move to Saved"].tap()
        app.buttons["Done"].tap()
        XCTAssertFalse(article.waitForExistence(timeout: 2))
        app.tabBars.buttons["Saved"].tap()
        XCTAssertTrue(article.waitForExistence(timeout: 5))
        app.buttons["Filter articles"].tap()
        app.buttons["Read (0)"].tap()
        XCTAssertFalse(article.waitForExistence(timeout: 2))
    }

    func testBulkReadAndFilterReset() throws {
        let app = isolatedApp()
        app.launchArguments.append("-enable-test-fixtures")
        app.launch()
        // URL entry has its own UI test. Start bulk actions with two known rows.
        fixtureButton("Add sample links offline", in: app).tap()
        let first = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "first.example.org")).firstMatch
        let second = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "second.example.org")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        app.buttons["Select"].tap()
        first.tap()
        second.tap()
        XCTAssertTrue(app.staticTexts["2 selected"].exists)
        let markRead = app.buttons["Mark read"]
        markRead.press(forDuration: 0.7)
        let tip = app.staticTexts["Mark read"]
        XCTAssertTrue(tip.waitForExistence(timeout: 3))
        XCTAssertTrue(tip.waitForNonExistence(timeout: 5))
        XCTAssertTrue(first.label.contains("Unread"))
        markRead.tap()
        XCTAssertFalse(first.label.contains("Unread"))
        XCTAssertFalse(second.label.contains("Unread"))
        app.buttons["Done"].tap()
        app.buttons["Filter articles"].tap()
        app.buttons["Unread (0)"].tap()
        XCTAssertFalse(first.exists)
        XCTAssertFalse(second.exists)
        app.buttons["Clear filters"].tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(second.exists)
        app.buttons["Select"].tap()
        app.buttons["Select all"].tap()
        XCTAssertTrue(app.staticTexts["2 selected"].waitForExistence(timeout: 5))
        app.buttons["Deselect all"].tap()
        XCTAssertTrue(app.buttons["Select all"].waitForExistence(timeout: 5))
        app.buttons["Select all"].tap()
        app.buttons["Archive selected"].tap()
        app.buttons["Done"].tap()
        XCTAssertFalse(first.exists)
        XCTAssertFalse(second.exists)
        app.tabBars.buttons["Archive"].tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(second.exists)
    }

    func testAddLinkWithTypedURL() throws {
        let app = isolatedApp()
        app.launch()
        app.buttons["Add link"].tap()
        let field = app.textFields["URL"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("invalid")
        app.buttons["Save link"].tap()
        XCTAssertTrue(app.staticTexts["link-error"].waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "invalid")
        field.press(forDuration: 1)
        if app.menuItems["Select All"].waitForExistence(timeout: 2) {
            app.menuItems["Select All"].tap()
            field.typeText("https://example.com/typed-link")
        } else {
            field.tap()
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 7) + "https://example.com/typed-link")
        }
        app.buttons["Save link"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "example.com")).firstMatch.waitForExistence(timeout: 5))
    }

    func testCopyURLAndPasteRestoresDeletedArticle() throws {
        let app = isolatedApp()
        app.launch()
        app.buttons["Add link"].tap()
        let field = app.textFields["URL"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("https://example.com/copied-link")
        app.buttons["Save link"].tap()

        let article = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "example.com")).firstMatch
        XCTAssertTrue(article.waitForExistence(timeout: 5))
        article.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Copy URL"].waitForExistence(timeout: 5))
        app.buttons["Copy URL"].tap()
        article.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 5))
        app.buttons["Delete"].tap()
        XCTAssertFalse(article.waitForExistence(timeout: 2))

        app.buttons["Add link"].tap()
        let paste = app.buttons["Paste"]
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        paste.tap()
        let restored = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "example.com")).firstMatch
        XCTAssertTrue(restored.waitForExistence(timeout: 10))
    }

    func testPublisherLoginCanBeRememberedReopenedAndRemoved() throws {
        let app = isolatedApp()
        app.launch()
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts["Publisher websites"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Open browser"].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Saved cookies don’t guarantee")).firstMatch.exists)
        app.buttons["Add Login"].tap()
        let address = app.textFields["publisher-login-address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap()
        address.typeText("https://example.com")
        app.buttons["publisher-login-go"].tap()
        XCTAssertTrue(app.staticTexts["Saving login for example.com"].waitForExistence(timeout: 5))
        app.buttons["Finish"].tap()
        let login = app.buttons["example.com"]
        XCTAssertTrue(login.waitForExistence(timeout: 5))

        app.terminate()
        app.launch()
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(login.waitForExistence(timeout: 5))
        login.tap()
        XCTAssertTrue(app.navigationBars["Browser"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        revealTrailingAction(on: login)
        let remove = app.buttons["Remove"]
        XCTAssertTrue(remove.waitForExistence(timeout: 3))
        remove.tap()
        XCTAssertTrue(login.waitForNonExistence(timeout: 10))
        app.terminate()
        app.launch()
        app.tabBars.buttons["Settings"].tap()
        XCTAssertFalse(login.exists)
    }

    func testOrdinarySettingsHidesTestFixtures() throws {
        let app = isolatedApp()
        app.launch()
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.buttons["Add Login"].waitForExistence(timeout: 5))
        let built = app.staticTexts["Built"]
        for _ in 0..<4 where !built.exists { app.swipeUp() }
        XCTAssertTrue(built.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Published"].exists)
        XCTAssertTrue(app.staticTexts["Version"].exists)
        XCTAssertFalse(app.staticTexts["Test fixtures"].exists)
        XCTAssertFalse(app.buttons["Import sample newsletter"].exists)
        XCTAssertFalse(app.buttons["Add fixture article"].exists)
        XCTAssertFalse(app.buttons["simulate-connection"].exists)
    }

    func testSavedLinkWaitsOfflineAndFetchesAfterReconnect() throws {
        let app = isolatedApp()
        app.launchArguments.append("-enable-test-fixtures")
        app.launch()
        importNewsletter(in: app)

        setSimulatedOffline(true, in: app)
        app.tabBars.buttons["Inbox"].tap()

        let newsletter = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "The Pelican Post")).firstMatch
        XCTAssertTrue(newsletter.waitForExistence(timeout: 5))
        newsletter.tap()
        let reader = app.webViews.firstMatch
        XCTAssertTrue(reader.waitForExistence(timeout: 20))
        let articleLink = reader.links["article link"]
        XCTAssertTrue(articleLink.waitForExistence(timeout: 45))
        XCTAssertTrue(articleLink.wait(for: \.isHittable, toEqual: true, timeout: 10))
        articleLink.tap()
        XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 5))
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Link saved"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()

        let waiting = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Waiting for a connection")).firstMatch
        XCTAssertTrue(waiting.waitForExistence(timeout: 5))
        XCTAssertTrue(waiting.label.contains("127.0.0.1"))

        setSimulatedOffline(false, in: app)
        app.tabBars.buttons["Inbox"].tap()
        let title = "The Last Light at Harbor Point"
        let fetched = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                                                       title, "Available offline")).firstMatch
        XCTAssertTrue(waiting.waitForNonExistence(timeout: 10), "The queued link did not leave the offline state")
        // Navigation, media warm-up and packaging can each take several seconds.
        if !fetched.waitForExistence(timeout: 50) {
            let rows = app.buttons.allElementsBoundByIndex.map(\.label)
            XCTFail("Missing the offline article after reconnect. Fixture rows: \(rows)")
        }
    }

    func testNewsletterImportAndSavedLinkSurviveRelaunch() throws {
        let app = XCUIApplication()
        let arguments = ["-library-test-id", UUID().uuidString, "-enable-test-fixtures"]
        app.launchArguments = arguments
        app.launch()

        XCTAssertTrue(app.staticTexts["Room for a good read"].waitForExistence(timeout: 10))
        importNewsletter(in: app)

        let newsletter = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "The Pelican Post")).firstMatch
        XCTAssertTrue(newsletter.waitForExistence(timeout: 5))
        newsletter.tap()
        let webView = app.webViews.firstMatch
        XCTAssertTrue(webView.waitForExistence(timeout: 5))
        let articleLink = webView.links["article link"]
        XCTAssertTrue(articleLink.waitForExistence(timeout: 10))
        XCTAssertTrue(articleLink.isHittable)
        XCTAssertTrue(webView.staticTexts["The Pelican Post"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Imported newsletter"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        articleLink.tap()
        let save = app.buttons["Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Open"].exists)
        XCTAssertTrue(app.buttons["Share"].exists)
        save.tap()
        XCTAssertTrue(app.staticTexts["Link saved"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        let savedLink = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "127.0.0.1")).firstMatch
        XCTAssertTrue(savedLink.waitForExistence(timeout: 5))

        app.terminate()
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "The Pelican Post")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(savedLink.waitForExistence(timeout: 5))
    }

    func testSearchDownloadedTextAndFavorite() throws {
        let app = isolatedApp()
        app.launchArguments.append("-enable-test-fixtures")
        app.launch()
        fixtureButton("Add sample links offline", in: app).tap()
        importNewsletter(in: app)
        let issue = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "The Pelican Post")).firstMatch
        let other = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "first.example.org")).firstMatch
        XCTAssertTrue(issue.waitForExistence(timeout: 5))
        XCTAssertTrue(other.exists)
        issue.press(forDuration: 0.8)
        app.buttons["Favorite"].tap()
        app.buttons["Search"].tap()
        let field = app.textFields["library-search"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("sample newsletter\n")
        XCTAssertTrue(other.waitForNonExistence(timeout: 5))
        XCTAssertTrue(issue.waitForExistence(timeout: 5))
        app.buttons["Filter articles"].tap()
        app.buttons["Favorites only (1)"].tap()
        app.buttons["Select"].tap()
        app.buttons["Select all"].tap()
        XCTAssertTrue(app.staticTexts["1 selected"].exists)
        app.buttons["Done"].tap()
        app.buttons["Cancel"].tap()
        XCTAssertFalse(other.exists)
        app.buttons["Clear filters"].tap()
        XCTAssertTrue(other.waitForExistence(timeout: 5))
    }

    func testNewsletterPriorityAndStickySort() throws {
        let app = isolatedApp()
        app.launchArguments.append("-enable-test-fixtures")
        app.launch()
        importNewsletter(in: app)
        let issue = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "The Pelican Post")).firstMatch
        XCTAssertTrue(issue.waitForExistence(timeout: 5))
        issue.press(forDuration: 0.8)
        app.buttons["New newsletter rule"].tap()
        app.buttons["newsletterRuleEditor.priority"].tap()
        app.buttons["P1 · Highest"].tap()
        app.buttons["newsletterRuleEditor.save"].tap()
        XCTAssertTrue(issue.waitForExistence(timeout: 5))
        XCTAssertTrue(issue.label.contains("P1 · Highest"))
        app.buttons["Sort articles"].tap()
        app.buttons["Priority"].tap()
        app.terminate()
        app.launch()
        XCTAssertTrue(issue.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["Sort articles"].value as? String, "Priority")
        XCTAssertTrue(issue.label.contains("P1 · Highest"))
        issue.press(forDuration: 0.8)
        app.buttons["Item priority"].tap()
        app.buttons["P3 · Normal"].tap()
        XCTAssertTrue(issue.label.contains("P3 · Normal"))
    }

    private func isolatedApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-library-test-id", UUID().uuidString]
        return app
    }

    private func importNewsletter(in app: XCUIApplication) {
        fixtureButton("Import sample newsletter", in: app).tap()
    }

    private func fixtureButton(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.tabBars.buttons["Settings"].tap()
        let button = app.buttons[identifier]
        // Settings uses a lazy list. One swipe may not reach the fixtures.
        for _ in 0..<3 {
            if button.exists && button.isHittable { return button }
            app.swipeUp()
        }
        XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 5))
        return button
    }

    private func setSimulatedOffline(_ offline: Bool, in app: XCUIApplication) {
        let control = fixtureButton("simulate-connection", in: app)
        XCTAssertEqual(control.label, offline ? "Simulate offline" : "Simulate reconnect")
        control.tap()
        XCTAssertEqual(control.label, offline ? "Simulate reconnect" : "Simulate offline")
    }

    private func revealTrailingAction(on element: XCUIElement) {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: element.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5)))
    }

    private func dragRow(_ element: XCUIElement, right: Bool, fraction: CGFloat = 0, points: CGFloat? = nil) {
        let start = element.coordinate(withNormalizedOffset: CGVector(dx: right ? 0.15 : 0.85, dy: 0.5))
        let distance = points ?? (element.frame.width * fraction)
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: right ? distance : -distance, dy: 0)))
    }
}
