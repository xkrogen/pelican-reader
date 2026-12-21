import UIKit
import XCTest
@testable import PelicanReader

final class ReadingPositionTests: XCTestCase {
    @MainActor
    func testRestoresAfterNavigationAndLateLayoutWithoutReportingProgress() async throws {
        let reader = ReaderScroll()
        reader.scrollView.contentSize.height = 0
        reader.observer.beginDocument(at: 0.5)
        reader.observer.finishLoading(in: reader.scrollView)
        XCTAssertEqual(reader.scrollView.contentOffset.y, -60)

        reader.scrollView.contentSize.height = 2400
        try await reader.waitForOffset(820)
        XCTAssertEqual(reader.chrome.titleProgress, 1)
        XCTAssertTrue(reader.chrome.controlsVisible)
        XCTAssertTrue(reader.progress.isEmpty)

        reader.scrollView.bounds.size.height = 600
        try await reader.waitForOffset(920)
        XCTAssertTrue(reader.chrome.controlsVisible)
        XCTAssertTrue(reader.progress.isEmpty)
    }

    @MainActor
    func testDragCancelsPendingRestoreAndDecelerationReportsProgress() async throws {
        let reader = ReaderScroll()
        reader.observer.beginDocument(at: 0.5)
        reader.observer.finishLoading(in: reader.scrollView)
        XCTAssertEqual(reader.scrollView.contentOffset.y, 820)

        reader.scrollView.contentSize.height = 2640
        reader.scrollView.simulatedDragging = true
        reader.observer.scrollViewWillBeginDragging(reader.scrollView)
        reader.scroll(to: 440)
        reader.scrollView.simulatedDragging = false

        // Let the restoration queued by the content-size change run.
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(reader.scrollView.contentOffset.y, 440)
        XCTAssertEqual(reader.progress, [0.25])

        reader.scrollView.simulatedDecelerating = true
        reader.scroll(to: 2000)
        reader.scroll(to: 2050)
        reader.scrollView.simulatedDecelerating = false
        XCTAssertEqual(reader.progress, [0.25, 1])
    }

    @MainActor
    func testLoadingAndTeardownDoNotReportScrollFromAnOldDocument() {
        let reader = ReaderScroll()
        reader.observer.beginDocument(at: 0.5)
        reader.observer.finishLoading(in: reader.scrollView)
        reader.observer.endDocument()
        reader.scrollView.simulatedDecelerating = true
        reader.scroll(to: 200)

        reader.observer.beginDocument(at: 0.25)
        reader.scroll(to: 50)
        reader.scrollView.simulatedDecelerating = false
        reader.observer.finishLoading(in: reader.scrollView)
        XCTAssertEqual(reader.scrollView.contentOffset.y, 380)
        XCTAssertTrue(reader.progress.isEmpty)
    }

    @MainActor
    private final class ReaderScroll {
        let scrollView = TestScrollView(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        let observer = ReadingScrollObserver()
        var chrome = ReadingChrome()
        var progress: [Double] = []

        init() {
            scrollView.contentSize = CGSize(width: 390, height: 2400)
            observer.attach(to: scrollView, insets: UIEdgeInsets(top: 60, left: 0, bottom: 100, right: 0))
            observer.onChange = { [weak self] in self?.chrome = $0 }
            observer.onProgress = { [weak self] in self?.progress.append($0) }
        }

        func scroll(to y: CGFloat) {
            scrollView.contentOffset.y = y
            observer.scrollViewDidScroll(scrollView)
        }

        func waitForOffset(_ expected: CGFloat) async throws {
            let deadline = ContinuousClock.now + .seconds(2)
            while scrollView.contentOffset.y != expected, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(scrollView.contentOffset.y, expected, accuracy: 0.5)
        }
    }

    @MainActor
    private final class TestScrollView: UIScrollView {
        var simulatedDragging = false
        var simulatedDecelerating = false
        override var isDragging: Bool { simulatedDragging }
        override var isDecelerating: Bool { simulatedDecelerating }
    }
}
