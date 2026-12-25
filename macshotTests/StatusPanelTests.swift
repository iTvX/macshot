import Cocoa
import XCTest

/// The menu bar panel replaced a native menu, so nothing but these tests notices a
/// command that is no longer on it.
@MainActor
final class StatusPanelTests: XCTestCase {

    private final class Log { var commands: [String] = [] }

    private func makePanel(entries: Int = 1) -> (StatusPanelView, Log) {
        let log = Log()
        let note: (String) -> () -> Void = { name in { log.commands.append(name) } }
        let actions = StatusPanelActions(
            capture: { log.commands.append("capture.\($0.rawValue)") },
            recordArea: note("recordArea"), recordScreen: note("recordScreen"), showRecordings: note("showRecordings"),
            copyHistoryEntry: { log.commands.append("copy.\($0.id)") },
            showHistory: note("showHistory"), clearHistory: note("clearHistory"),
            openImage: note("openImage"), openVideo: note("openVideo"),
            openFromClipboard: note("openFromClipboard"), pinFromClipboard: note("pinFromClipboard"),
            openSettings: note("openSettings"), checkForUpdates: note("checkForUpdates"), quit: note("quit"))
        let history = (0..<entries).map {
            HistoryEntry(id: "entry\($0)", fileExtension: "png", timestamp: Date(), pixelWidth: 800, pixelHeight: 600)
        }
        return (StatusPanelView(actions: actions, entries: history) { $0() }, log)
    }

    private var everyCommand: Set<String> {
        Set(CaptureMenuItemID.allCases.map { "capture.\($0.rawValue)" } + [
            "recordArea", "recordScreen", "showRecordings", "copy.entry0", "showHistory", "clearHistory", "openImage",
            "openVideo", "openFromClipboard", "pinFromClipboard", "openSettings", "checkForUpdates", "quit"])
    }

    func testEveryMenuCommandIsOnThePanelOnce() {
        withDefaults(["captureDelaySeconds": nil, "captureMenuItemOrder": nil]) {
            let (panel, log) = makePanel()
            for control in panel.focusables where !(control is PanelSegments) { control.activateFromKeyboard() }
            XCTAssertEqual(Set(log.commands), everyCommand)
            XCTAssertEqual(log.commands.count, everyCommand.count, "a command appears twice")
        }
    }

    func testDelayChoicesAreSaved() throws {
        try withDefaults(["captureDelaySeconds": 5]) {
            let (panel, _) = makePanel()
            let segments = try XCTUnwrap(panel.focusables.compactMap { $0 as? PanelSegments }.first)
            XCTAssertEqual(StatusPanelView.delayChoices[segments.selectedIndex], 5)
            for (index, seconds) in StatusPanelView.delayChoices.enumerated() {
                segments.select(index)
                XCTAssertEqual(UserDefaults.standard.integer(forKey: "captureDelaySeconds"), seconds)
            }
        }
    }

    func testControlsFitThePanelWithoutOverlapping() {
        for entries in [0, 1, 40] {
            let (panel, _) = makePanel(entries: entries)
            let controls = panel.subviews.filter { $0 is PanelButton || $0 is PanelSegments }
            for (index, control) in controls.enumerated() {
                XCTAssertTrue(panel.bounds.contains(control.frame), "\(control.frame) outside \(panel.bounds)")
                for other in controls[(index + 1)...] {
                    XCTAssertFalse(control.frame.insetBy(dx: 0.5, dy: 0.5).intersects(other.frame.insetBy(dx: 0.5, dy: 0.5)))
                }
            }
        }
    }

    func testPanelStaysOnScreenUnderItsStatusItem() {
        let size = NSSize(width: 360, height: 520)
        // A normal display, one to the left of it, and one too short for the panel.
        for visible in [NSRect(x: 0, y: 60, width: 1512, height: 884), NSRect(x: -1920, y: 200, width: 1920, height: 1050),
                        NSRect(x: 0, y: 0, width: 1024, height: 400)] {
            for x in stride(from: visible.minX, through: visible.maxX, by: 64) {
                let anchor = NSRect(x: x, y: visible.maxY + 1, width: 30, height: 24)
                let frame = NSRect(origin: StatusPanelController.origin(for: size, below: anchor, visible: visible), size: size)
                XCTAssertGreaterThanOrEqual(frame.minX, visible.minX)
                XCTAssertLessThanOrEqual(frame.maxX, visible.maxX)
                XCTAssertGreaterThanOrEqual(frame.minY, visible.minY, "the commands at the bottom stay reachable")
                if visible.height > size.height { XCTAssertLessThan(frame.maxY, anchor.minY) }
            }
        }
    }
}
