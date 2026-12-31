import XCTest

final class LinkBrowserUITests: XCTestCase {
    @MainActor
    func testSavedArticleRestoresReadingPositionAfterRelaunch() async throws {
        guard (try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:8765/health")!)) != nil else {
            throw XCTSkip("Start Scripts/fixture_server.py for the reading progress test.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-library-test-id", UUID().uuidString, "-enable-test-fixtures"]
        app.launch()
        app.buttons["Add link"].tap()
        let address = app.textFields["URL"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap()
        address.typeText("http://127.0.0.1:8765/start")
        app.buttons["Save link"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                                                   "The Last Light at Harbor Point", "Available offline")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 50))
        row.tap()
        let reader = app.webViews.firstMatch
        XCTAssertTrue(reader.waitForExistence(timeout: 20))
        let marker = reader.staticTexts["A record made by hand"].firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout: 45))
        let start = reader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
        let end = reader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32))
        for _ in 0..<5 where !marker.isHittable {
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        XCTAssertTrue(marker.isHittable, "The article midpoint should be visible before closing")
        let previousY = marker.frame.midY
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
        app.terminate()
        app.launch()
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let percent = try XCTUnwrap((row.value as? String)?.split(separator: "%").first.flatMap { Int($0) })
        XCTAssertTrue((1...99).contains(percent), "Expected partial reading progress, got \(percent)%")
        row.tap()
        XCTAssertTrue(marker.waitForExistence(timeout: 20))
        XCTAssertTrue(marker.wait(for: \.isHittable, toEqual: true, timeout: 15),
                      "The reader should restore the visible article content")
        XCTAssertEqual(marker.frame.midY, previousY, accuracy: 30)
    }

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
        // This is the first preview after the fixture sets its cookie.
        let protectedLink = reader.links["Protected story link"]
        XCTAssertTrue(protectedLink.waitForExistence(timeout: 45), "The offline document did not expose its links")
        XCTAssertTrue(protectedLink.wait(for: \.isHittable, toEqual: true, timeout: 10))
        protectedLink.tap()
        let open = app.buttons["Open"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        let previewTitle = app.staticTexts["link-preview-title"]
        XCTAssertTrue(previewTitle.wait(for: \.label, toEqual: "The Last Light at Harbor Point", timeout: 35),
                      "The collapsed preview should show the authenticated destination title before expansion")
        app.buttons["Swipe up to preview"].tap()
        let protectedBody = app.webViews.staticTexts["The Last Light at Harbor Point"].firstMatch
        XCTAssertTrue(protectedBody.waitForExistence(timeout: 35))
        let markPreview = app.webViews.buttons["Mark preview"].firstMatch
        XCTAssertTrue(markPreview.waitForExistence(timeout: 10))
        markPreview.tap()
        XCTAssertTrue(app.webViews.buttons["Preview state retained"].firstMatch.waitForExistence(timeout: 5))
        open.tap()
        XCTAssertTrue(app.navigationBars["Browser"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.webViews.staticTexts["The Last Light at Harbor Point"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(app.webViews.buttons["Preview state retained"].firstMatch.waitForExistence(timeout: 10),
                      "Open should retain the expanded preview's live page state")
        // Navigate to a short, capturable fixture and exercise the browser history.
        let browser = app.webViews
        let chart = browser.links["Read the chart"].firstMatch
        XCTAssertTrue(chart.waitForExistence(timeout: 15))
        chart.tap()
        let feature = browser.staticTexts["Charting the harbor"].firstMatch
        XCTAssertTrue(feature.waitForExistence(timeout: 20))
        let back = app.buttons["Back"]
        XCTAssertTrue(back.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        back.tap()
        XCTAssertTrue(browser.staticTexts["The Last Light at Harbor Point"].firstMatch.waitForExistence(timeout: 20))
        let forward = app.buttons["Forward"]
        XCTAssertTrue(forward.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        forward.tap()
        XCTAssertTrue(feature.waitForExistence(timeout: 20))
        browser.buttons["Show key"].firstMatch.tap()
        XCTAssertTrue(browser.buttons["Hide key"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["Refresh"].tap()
        XCTAssertTrue(browser.buttons["Show key"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(feature.waitForExistence(timeout: 20))
        app.buttons["Save current page"].tap()
        XCTAssertTrue(app.staticTexts["Page saved"].waitForExistence(timeout: 10))
        let website = app.textFields["Website URL"]
        website.tap()
        website.typeText("draft")
        XCTAssertTrue((website.value as? String)?.contains("draft") == true)
        let toolbar = app.navigationBars["Browser"]
        toolbar.buttons["Done"].tap()
        XCTAssertTrue(toolbar.waitForNonExistence(timeout: 10))
        XCTAssertTrue(reader.waitForExistence(timeout: 10))
        let publicLink = reader.links["Public story link"]
        XCTAssertTrue(publicLink.waitForExistence(timeout: 45))
        XCTAssertTrue(publicLink.wait(for: \.isHittable, toEqual: true, timeout: 10))
        publicLink.tap()
        XCTAssertTrue(app.staticTexts["Public Harbor Preview"].waitForExistence(timeout: 15))
        let copy = app.buttons["Copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        copy.tap()
        XCTAssertTrue(app.staticTexts["Link copied"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Public Harbor Preview"].waitForNonExistence(timeout: 5))

        publicLink.tap()
        XCTAssertTrue(app.buttons["Swipe up to preview"].waitForExistence(timeout: 10))
        app.buttons["Swipe up to preview"].tap()
        let chartLink = app.webViews.links["Explore the chart"].firstMatch
        XCTAssertTrue(chartLink.waitForExistence(timeout: 15))
        chartLink.tap()
        XCTAssertTrue(app.webViews.staticTexts["Charting the harbor"].firstMatch.waitForExistence(timeout: 20))
        app.buttons["Open"].tap()
        XCTAssertTrue(app.navigationBars["Browser"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.webViews.staticTexts["Charting the harbor"].firstMatch.waitForExistence(timeout: 15),
                      "Open should use the page selected inside the expanded preview")
        app.navigationBars["Browser"].buttons["Done"].tap()
        XCTAssertTrue(reader.waitForExistence(timeout: 10))
        app.buttons["Done"].tap()
        let featureRow = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                                                           "Charting the harbor", "Available offline")).firstMatch
        XCTAssertTrue(featureRow.waitForExistence(timeout: 50))
        featureRow.tap()
        XCTAssertTrue(app.webViews.staticTexts["Charting the harbor"].firstMatch.waitForExistence(timeout: 20))
    }
}
