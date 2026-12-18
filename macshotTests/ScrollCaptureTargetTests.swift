import Carbon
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

    /// Auto Scroll parked the pointer on the page, where its events went. On
    /// Wikipedia it came to rest on links as the page scrolled under it, and a
    /// link's preview card covered the rows being captured until the matcher
    /// lost the page and Auto Scroll stopped. The events are aimed at the
    /// selection now, and the pointer goes onto the HUD.
    func testAutoScrollMovesThePointerOffThePageOntoTheHUD() throws {
        let browser = CGRect(x: 0, y: 40, width: 1150, height: 770)
        let selection = CGRect(x: 60, y: 140, width: 1070, height: 660)
        let hud = CGRect(x: 445, y: 806, width: 300, height: 36)
        // Where the drag that made the selection ended, when Auto Scroll
        // starts by itself.
        let place = try XCTUnwrap(ScrollCaptureController.autoScrollPointerPlacement(
            pointer: CGPoint(x: 1129, y: 799), selection: selection, window: browser, hud: hud))
        XCTAssertTrue(hud.contains(place))
        XCTAssertLessThan(place.x, hud.midX, "on the label, clear of the buttons")
        XCTAssertNotNil(ScrollCaptureController.autoScrollPointerPlacement(
            pointer: CGPoint(x: 20, y: 400), selection: selection, window: browser, hud: hud),
                        "beside the selection a preview card can still reach into it")
        XCTAssertNotNil(ScrollCaptureController.autoScrollPointerPlacement(
            pointer: CGPoint(x: 600, y: 400), selection: selection, window: nil, hud: hud),
                        "with the window unknown, the selection stands in for it")

        XCTAssertNil(ScrollCaptureController.autoScrollPointerPlacement(
            pointer: CGPoint(x: 700, y: 824), selection: selection, window: browser, hud: hud),
                     "already on the HUD, where it clicked Auto Scroll")
        XCTAssertNil(ScrollCaptureController.autoScrollPointerPlacement(
            pointer: CGPoint(x: 1200, y: 200), selection: selection, window: browser, hud: hud),
                     "off the captured window: nothing on the page to hover")
        XCTAssertNil(ScrollCaptureController.autoScrollPointerPlacement(
            pointer: CGPoint(x: 600, y: 400), selection: selection, window: browser, hud: nil))
    }

    /// The events land in the upper part of the selection, away from where
    /// new rows come in.
    func testAutoScrollAimsItsEventsAtTheUpperPartOfTheSelection() {
        let selection = CGRect(x: 60, y: 140, width: 1070, height: 660)
        XCTAssertEqual(ScrollCaptureController.autoScrollEventLocation(in: selection), CGPoint(x: 595, y: 371))
    }

    /// Scroll capture needs only Screen Recording; Auto Scroll needs events to
    /// reach other apps. On macOS 27.3 a grant for chosen apps passes the
    /// Accessibility check but not posted events: Auto Scroll then tries, and
    /// names the permission if the page doesn't move.
    func testAutoScrollGoesAsFarAsTheControlPermission() {
        XCTAssertEqual(ScrollCaptureAccess.autoScroll(canPostEvents: true, isTrusted: true), .allowed)
        XCTAssertEqual(ScrollCaptureAccess.autoScroll(canPostEvents: true, isTrusted: false), .allowed,
                       "a legacy grant can come through the event check alone")
        XCTAssertEqual(ScrollCaptureAccess.autoScroll(canPostEvents: false, isTrusted: true), .partial)
        XCTAssertEqual(ScrollCaptureAccess.autoScroll(canPostEvents: false, isTrusted: false), .missing)

        XCTAssertEqual(ScrollCaptureController.cannotScrollNote(canControlApps: true),
                       "Auto Scroll can't scroll this window — scroll manually")
        XCTAssertEqual(ScrollCaptureController.cannotScrollNote(canControlApps: false),
                       ScrollCaptureController.autoScrollPermissionNote)
        XCTAssertTrue(ScrollCaptureController.autoScrollPermissionNote.contains("Privacy & Security"))
    }

    /// Escape cancels through a hot key that needs no permission. Its handler
    /// shares the event dispatcher with `HotkeyManager`'s, so each passes on
    /// the other's events.
    func testTheEscapeHotKeyTakesOnlyItsOwnEvents() {
        XCTAssertEqual(ScrollCaptureEscapeHotKey.modifierSets, [0, UInt32(shiftKey)])
        XCTAssertTrue(ScrollCaptureEscapeHotKey.isOwn(EventHotKeyID(signature: 0x4D53_4553, id: 1)))
        XCTAssertTrue(ScrollCaptureEscapeHotKey.isOwn(EventHotKeyID(signature: 0x4D53_4553, id: 2)))
        XCTAssertFalse(ScrollCaptureEscapeHotKey.isOwn(EventHotKeyID(signature: 0x4D53_4553, id: 3)))
        XCTAssertFalse(ScrollCaptureEscapeHotKey.isOwn(EventHotKeyID(signature: 0x4D53_4854, id: 1)),
                       "HotkeyManager's signature")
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
