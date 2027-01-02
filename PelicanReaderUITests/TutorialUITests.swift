import XCTest

final class TutorialUITests: XCTestCase {
    func testFirstLaunchSkipRelaunchAndReplay() {
        let app = XCUIApplication()
        app.launchArguments = ["-library-test-id", UUID().uuidString, "-test-tutorial"]
        app.launch()
        XCTAssertTrue(app.staticTexts["reader-tutorial-title"].waitForExistence(timeout: 10))
        app.buttons["reader-tutorial-skip"].tap()
        XCTAssertTrue(app.tabBars.buttons["Settings"].waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Settings"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["reader-tutorial-title"].exists)
        app.tabBars.buttons["Settings"].tap()
        let replay = app.buttons["replay-tutorial"]
        for _ in 0..<5 where !replay.isHittable { app.swipeUp() }
        XCTAssertTrue(replay.waitForExistence(timeout: 5))
        replay.tap()
        XCTAssertTrue(app.staticTexts["reader-tutorial-title"].waitForExistence(timeout: 5))
        let title = app.staticTexts["reader-tutorial-title"]
        let firstTitle = title.label
        let target = app.buttons["reader-tutorial-target"]
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        target.tap()
        XCTAssertNotEqual(title.label, firstTitle)
        app.buttons["reader-tutorial-back"].tap()
        XCTAssertEqual(title.label, firstTitle)

        let done = app.buttons["reader-tutorial-done"]
        for _ in 0..<20 {
            if done.exists { break }
            let next = app.buttons["reader-tutorial-next"]
            guard next.waitForExistence(timeout: 5) else {
                XCTFail("Tutorial has neither Next nor Done")
                return
            }
            next.tap()
        }
        guard done.exists else {
            XCTFail("Tutorial did not reach Done within 20 steps")
            return
        }
        done.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
    }
}
