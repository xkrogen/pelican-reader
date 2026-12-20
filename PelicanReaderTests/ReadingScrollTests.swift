import UIKit
import XCTest
@testable import PelicanReader

final class ReadingScrollTests: XCTestCase {
    @MainActor
    func testTitleFollowsScrollWithoutChangingViewportOrInsets() {
        let reader = ScrollingReader()
        XCTAssertEqual(reader.scrollView.contentOffset.y, -60)

        reader.scroll(to: 30)
        XCTAssertEqual(reader.chrome.titleProgress, 0.5)
        reader.scroll(to: 60)
        XCTAssertEqual(reader.chrome.titleProgress, 1)
        XCTAssertFalse(reader.chrome.controlsVisible)
        reader.scroll(to: 0)
        XCTAssertEqual(reader.chrome.titleProgress, 0)
        XCTAssertTrue(reader.chrome.controlsVisible)

        XCTAssertEqual(reader.scrollView.bounds.size, CGSize(width: 393, height: 800))
        XCTAssertEqual(reader.scrollView.contentInset, UIEdgeInsets(top: 60, left: 0, bottom: 100, right: 0))
    }

    @MainActor
    func testControlsFollowAccumulatedDirectionAndIgnoreSmallReversals() {
        let reader = ScrollingReader()
        for offset in stride(from: CGFloat(0), through: 100, by: 1) {
            reader.scroll(to: offset)
        }
        XCTAssertFalse(reader.chrome.controlsVisible)

        reader.scroll(to: 95)
        reader.scroll(to: 97)
        XCTAssertFalse(reader.chrome.controlsVisible)
        for offset in stride(from: CGFloat(96), through: 86, by: -1) {
            reader.scroll(to: offset)
        }
        XCTAssertTrue(reader.chrome.controlsVisible)
        XCTAssertEqual(reader.chrome.titleProgress, 1)

        reader.scroll(to: 104)
        XCTAssertFalse(reader.chrome.controlsVisible)
    }

    @MainActor
    func testControlsRevealAtEndAndStayVisibleDuringBounce() {
        let reader = ScrollingReader()
        reader.scroll(to: 200)
        XCTAssertFalse(reader.chrome.controlsVisible)
        reader.scroll(to: reader.end - 12)
        XCTAssertTrue(reader.chrome.controlsVisible)
        reader.scroll(to: reader.end + 37)
        reader.scroll(to: reader.end)
        XCTAssertTrue(reader.chrome.controlsVisible)
    }

    @MainActor
    private final class ScrollingReader {
        let scrollView = UIScrollView(frame: CGRect(x: 0, y: 0, width: 393, height: 800))
        let observer = ReadingScrollObserver()
        var chrome = ReadingChrome()
        var end: CGFloat {
            scrollView.contentSize.height - scrollView.bounds.height
                + scrollView.contentInset.top + scrollView.contentInset.bottom
        }

        init() {
            scrollView.contentSize = CGSize(width: 393, height: 2400)
            observer.attach(to: scrollView, insets: UIEdgeInsets(top: 60, left: 0, bottom: 100, right: 0))
            observer.onChange = { [weak self] in self?.chrome = $0 }
        }

        func scroll(to offset: CGFloat) {
            scrollView.contentOffset.y = offset - scrollView.contentInset.top
            observer.scrollViewDidScroll(scrollView)
        }
    }
}
