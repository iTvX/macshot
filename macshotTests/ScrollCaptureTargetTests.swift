import CoreGraphics
import XCTest

/// Which window a scroll capture reads from, and when another window gets in
/// front of it. A window of another app in front must stop the capture from
/// stitching it and Auto Scroll from scrolling it; found on a real capture,
/// where a chat app came in front of the browser being captured and its
/// conversation was scrolled and stitched into the page.
@MainActor
final class ScrollCaptureTargetTests: XCTestCase {

    private let centre = CGPoint(x: 400, y: 500)

    /// One entry of a `CGWindowListCopyWindowInfo` list, with its values as
    /// the window server delivers them (NSNumber, NSDictionary).
    private func window(_ number: Int, pid: pid_t, _ rect: CGRect, layer: Int = 0, alpha: Double = 1) -> [String: Any] {
        [kCGWindowNumber as String: NSNumber(value: number), kCGWindowOwnerPID as String: NSNumber(value: pid),
         kCGWindowLayer as String: NSNumber(value: layer), kCGWindowAlpha as String: NSNumber(value: alpha),
         kCGWindowBounds as String: rect.dictionaryRepresentation as NSDictionary]
    }

    private let browser = CGRect(x: 0, y: 300, width: 1000, height: 700)
    private let chat = CGRect(x: 200, y: 100, width: 900, height: 800)

    func testTheTargetIsTheFrontmostOrdinaryWindowUnderTheSelection() throws {
        let list = [
            window(1, pid: 50, CGRect(x: 0, y: 0, width: 1600, height: 1200), layer: 257),   // an overlay
            window(2, pid: 60, CGRect(x: 390, y: 490, width: 10, height: 10)),               // tiny
            window(3, pid: 61, chat, alpha: 0),                                              // invisible
            window(4, pid: 99, chat),                                                        // excluded (macshot)
            window(5, pid: 70, browser),
            window(6, pid: 80, chat),
        ]
        let target = try XCTUnwrap(ScrollCaptureTarget.window(at: centre, excluding: [4], in: list))
        XCTAssertEqual(target.windowID, 5)
        XCTAssertEqual(target.processID, 70)
        XCTAssertEqual(target.bounds, browser)
        XCTAssertNil(ScrollCaptureTarget.window(at: CGPoint(x: 1500, y: 1100), excluding: [], in: list),
                     "nothing ordinary under the point")
    }

    func testAnotherAppsWindowInFrontCoversTheTarget() throws {
        let target = try XCTUnwrap(ScrollCaptureTarget.window(at: centre, excluding: [], in: [window(5, pid: 70, browser)]))
        let chatInFront = ScrollCaptureTarget.window(at: centre, excluding: [],
                                                     in: [window(6, pid: 80, chat), window(5, pid: 70, browser)])
        XCTAssertTrue(ScrollCaptureTarget.isCovering(chatInFront, target: target))
    }

    func testTheTargetsOwnWindowsDoNotCoverIt() throws {
        let target = try XCTUnwrap(ScrollCaptureTarget.window(at: centre, excluding: [], in: [window(5, pid: 70, browser)]))
        // A sheet or a second document window of the same app.
        let ownWindow = ScrollCaptureTarget.window(at: centre, excluding: [],
                                                   in: [window(7, pid: 70, chat), window(5, pid: 70, browser)])
        XCTAssertFalse(ScrollCaptureTarget.isCovering(ownWindow, target: target))
        XCTAssertFalse(ScrollCaptureTarget.isCovering(target, target: target))
    }

    func testOnlyOrdinaryWindowsCanCoverTheTarget() throws {
        let target = try XCTUnwrap(ScrollCaptureTarget.window(at: centre, excluding: [], in: [window(5, pid: 70, browser)]))
        // Notifications, menus and macshot's own panels sit above layer 0.
        let floating = ScrollCaptureTarget.window(at: centre, excluding: [9], in: [
            window(8, pid: 80, chat, layer: 20), window(9, pid: 99, chat), window(5, pid: 70, browser)])
        XCTAssertFalse(ScrollCaptureTarget.isCovering(floating, target: target))
        XCTAssertFalse(ScrollCaptureTarget.isCovering(nil, target: target), "an empty spot covers nothing")
    }

    func testTheHUDNamesTheMostPressingProblem() {
        let covered = ScrollCaptureController.status(covered: true, lost: true, note: "note")
        XCTAssertEqual(covered, "Another window is in front of the capture — bring it back to continue")
        XCTAssertEqual(ScrollCaptureController.status(covered: false, lost: true, note: "note"),
                       "Scrolled too fast — scroll back a little")
        XCTAssertEqual(ScrollCaptureController.status(covered: false, lost: false, note: "note"), "note")
        XCTAssertNil(ScrollCaptureController.status(covered: false, lost: false, note: nil))
    }
}
