import Cocoa
import ScreenCaptureKit

// MARK: - ScrollCaptureController

/// Runs a scroll capture session: gives the window under the selection the
/// focus a click would have given it, follows the user's scrolling (or scrolls
/// by itself), and builds one tall image.
///
/// Frames are grabbed and stitched on background queues (`ScrollFrameGrabber`,
/// `ScrollCaptureEngine`). This class only reacts to input and updates the UI,
/// so the main thread — and with it the user's scrolling — never waits on
/// capture work. Nothing here intercepts the user's mouse: the app being
/// captured sees exactly the events it would without macshot.
@MainActor
final class ScrollCaptureController {

    private enum Phase { case idle, starting, active, finishing, finished, cancelled }

    // MARK: - Public state

    private(set) var stripCount: Int = 0
    private(set) var stitchedPixelSize: CGSize = .zero
    var isActive: Bool { phase == .active }
    private(set) var autoScrollActive: Bool = false
    /// A short note for the HUD while the user has to do something.
    private(set) var statusMessage: String?

    // MARK: - Callbacks

    /// Size, auto-scroll state or status changed.
    var onProgressChanged: (() -> Void)?
    var onPreviewUpdated: ((NSImage) -> Void)?
    var onSessionDone: ((NSImage?) -> Void)?

    // MARK: - Config

    /// macshot's own windows: never taken for the window being captured.
    var excludedWindowIDs: [CGWindowID] = []
    /// Frames are composited from the windows below this one (the HUD), which
    /// keeps it — and anything else macshot shows above it — out of the image.
    var captureBelowWindowID: CGWindowID = kCGNullWindowID
    /// The HUD's frame (AppKit screen coordinates): where Auto Scroll leaves
    /// the pointer.
    var hudFrame: () -> NSRect? = { nil }

    // MARK: - Settings

    private var autoScrollEnabled: Bool = false
    private var autoScrollSpeed: Int = 3
    private var maxScrollHeight: Int = 30000
    private var frozenDetectionEnabled: Bool = true

    // MARK: - Private

    private let captureRect: NSRect
    private let screen: NSScreen
    private let backingScale: CGFloat
    private var captureRectCG: CGRect = .zero  // global, top-left origin
    private var primaryScreenHeight: CGFloat = 0
    private var phase = Phase.idle

    private var grabber: ScrollFrameGrabber?
    private var engine: ScrollCaptureEngine?
    /// The one task that grabs and stitches; manual and auto mode share it so
    /// grabs never overlap.
    private var loopTask: Task<Void, Never>?

    // Manual scrolling
    private var scrollMonitorGlobal: Any?
    private var scrollMonitorLocal: Any?
    private var lastScrollActivity: TimeInterval = 0
    /// The user's latest scrolling went up: rows scrolled past are being
    /// taken out of the image again.
    private var isScrollingBack = false
    private var lastGrabWasSettled = true
    /// Pause between grabs while the content moves.
    private let manualInterval: TimeInterval = 0.07
    /// How long after the last scroll event the content is still watched.
    private let quietInterval: TimeInterval = 0.25
    /// Longest wait for the page to come to rest after the last scroll event.
    private let settleTimeout: TimeInterval = 1.0

    // Auto-scroll
    private var planner: AutoScrollPlanner?
    private var needsPointerPlacement = false
    private var viewportPixels = 0
    private var autoScrollNote: String?

    // Coverage
    /// The window being captured: the one under the selection at the start.
    private var target: ScrollCaptureTarget?
    /// Another app's window is in front of the target under the selection.
    private var isCovered = false
    private var reportIsLost = false

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: - Init

    init(captureRect: NSRect, screen: NSScreen) {
        self.captureRect = captureRect
        self.screen      = screen
        self.backingScale = screen.backingScaleFactor
    }

    // MARK: - Session

    func startSession() async {
        guard phase == .idle else { return }
        phase = .starting

        let ud = UserDefaults.standard
        autoScrollEnabled = ud.object(forKey: "scrollAutoScrollEnabled") as? Bool ?? false
        autoScrollSpeed = ud.object(forKey: "scrollAutoScrollSpeed") as? Int ?? 3
        maxScrollHeight = ud.object(forKey: "scrollMaxHeight") as? Int ?? 30000
        frozenDetectionEnabled = ud.object(forKey: "scrollFrozenDetection") as? Bool ?? true

        // AppKit coordinates → global CG coordinates (top-left origin).
        primaryScreenHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        captureRectCG = globalRect(captureRect)

        let target = ScrollCaptureTarget.window(
            at: CGPoint(x: captureRectCG.midX, y: captureRectCG.midY), excluding: Set(excludedWindowIDs))
        self.target = target
        if let target {
            let bundleIdentifier = NSRunningApplication(processIdentifier: target.processID)?.bundleIdentifier
            guard !CaptureExclusionStore.contains(bundleIdentifier: bundleIdentifier) else {
                endStartup()
                return
            }
        }

        var filter: SCContentFilter?
        var configuration: SCStreamConfiguration?
        if CaptureExclusionStore.hasConfiguredApplications {
            guard let prepared = await prepareExclusionCapture() else {
                if phase == .starting { endStartup() }
                return
            }
            (filter, configuration) = prepared
        }
        guard phase == .starting else { return }

        let grabber = ScrollFrameGrabber(rect: captureRectCG, belowWindowID: captureBelowWindowID,
                                         filter: filter, configuration: configuration)
        let engine = ScrollCaptureEngine(
            heightPreference: maxScrollHeight,
            handlesPinnedContent: frozenDetectionEnabled,
            scrollbarAllowance: Int((18 * backingScale).rounded(.up)),
            previewWidth: Int((200 * backingScale).rounded()))
        self.grabber = grabber
        self.engine = engine

        // Without focus some apps ignore scrolling until the user clicks into
        // them; hand it over the way that click would.
        if let target { await focus(target) }
        guard phase == .starting else { return }
        // Lets the window under the pointer update its hover and scroll
        // target. It's synthetic input, so only with the control permission;
        // the user's own wheel reaches the window without it.
        if ScrollCaptureAccess.canControlApps { ScrollCaptureInput.refreshPointer() }
        // Let the window redraw in its focused appearance before the first frame.
        try? await Task.sleep(nanoseconds: 120_000_000)
        guard phase == .starting else { return }

        guard let first = await captureFirstFrame(grabber: grabber, engine: engine) else {
            if phase == .starting { endStartup() }
            return
        }
        guard phase == .starting else { return }
        phase = .active
        viewportPixels = Int(first.outputPixelSize.height)
        lastScrollActivity = now
        apply(first)

        if autoScrollEnabled, ScrollCaptureAccess.autoScroll != .missing {
            startAutoScroll()
        } else {
            // Without the control permission the capture still runs, on the
            // user's own scrolling.
            startManualScrollMonitors()
            if autoScrollEnabled { showAutoScrollPermissionNote() }
        }
    }

    /// Ends a session that never got going: nothing to deliver.
    private func endStartup() {
        phase = .finished
        tearDownInput()
        engine?.discard()
        onSessionDone?(nil)
    }

    /// Ends the capture and hands over the image.
    /// - Parameter lookingAgain: false when the page is no longer on screen.
    func stopSession(lookingAgain: Bool = true) {
        switch phase {
        case .idle, .starting:
            // The HUD and its Stop button are on screen before the first frame
            // lands; a stop then ends the session with nothing to show.
            endStartup()
        case .active:
            phase = .finishing
            let pendingLoop = loopTask
            // The image ends with what's on screen at Stop. Take one last
            // look: the page may still be moving under a running loop. With
            // the loop at rest, only something nothing here sees can have
            // moved it (a key press), by any distance; then the look counts
            // only if the page stitched so far shows where it is.
            let looksOnceMore = lookingAgain && !autoScrollActive
            let wasFollowing = loopTask != nil
            tearDownInput()
            Task { [weak self] in
                await pendingLoop?.value
                guard let self, self.phase == .finishing, let engine = self.engine else { return }
                if looksOnceMore, let image = await self.grabber?.grab() {
                    guard self.phase == .finishing else { return }
                    let covered = await self.refreshCoverage()
                    guard self.phase == .finishing else { return }
                    _ = await engine.ingest(image, pointer: pointerRect(in: image), stitch: !covered,
                                            scrollingBack: self.isScrollingBack, onlyIfRecognised: !wasFollowing)
                }
                guard self.phase == .finishing else { return }
                let finalImage = await engine.finish()
                guard self.phase == .finishing else { return }
                self.phase = .finished
                let result = finalImage.map { cg in
                    NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / self.backingScale,
                                                      height: CGFloat(cg.height) / self.backingScale))
                }
                self.onSessionDone?(result)
            }
        case .finishing, .finished, .cancelled:
            return
        }
    }

    func cancelSession() {
        // Valid in every phase, including while the first frame is still being
        // captured: the phase check keeps that startup from going on.
        guard phase != .finished, phase != .cancelled else { return }
        phase = .cancelled
        tearDownInput()
        loopTask?.cancel()
        engine?.discard()
    }

    private func tearDownInput() {
        removeManualScrollMonitors()
        autoScrollActive = false
        planner = nil
    }

    // MARK: - Focus

    /// Raises the target window and activates its app, unless it already has
    /// the focus.
    ///
    /// Raising one window of another app goes through the Accessibility API,
    /// so it needs the control permission. Without it the app is only
    /// activated, which brings its front window: usually the one being
    /// captured, and if not, the coverage check pauses the capture and says so.
    /// - Parameter force: raise and activate even when the app already has the
    ///   window focused: another app's window can be in front of it anyway.
    private func focus(_ target: ScrollCaptureTarget, force: Bool = false) async {
        guard target.processID != getpid(),
              let application = NSRunningApplication(processIdentifier: target.processID) else { return }
        let canRaise = ScrollCaptureAccess.canControlApps
        if !force {
            let isFrontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processID
            var alreadyFocused = isFrontmost
            if isFrontmost, canRaise { alreadyFocused = await offMain { target.isFocusedWindow() } }
            guard !alreadyFocused else { return }
        }
        guard phase == .starting else { return }
        if canRaise {
            await offMain { target.raiseWindow() }
            guard phase == .starting else { return }
        }
        AppDelegate.activateApp(application)
    }

    /// AppKit screen coordinates → global CG coordinates (top-left origin).
    private func globalRect(_ rect: NSRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryScreenHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    private func targetIsCovered(_ target: ScrollCaptureTarget) async -> Bool {
        let center = CGPoint(x: captureRectCG.midX, y: captureRectCG.midY)
        let excluded = Set(excludedWindowIDs)
        let top = await offMain { ScrollCaptureTarget.window(at: center, excluding: excluded) }
        return ScrollCaptureTarget.isCovering(top, target: target)
    }

    /// Whether another app's window is in front of the target, updating the
    /// HUD when that changes. While it is, nothing is stitched and Auto Scroll
    /// waits: the frames would show the other window, and the scroll events
    /// would scroll it.
    private func refreshCoverage() async -> Bool {
        guard let target else { return false }
        let covered = await targetIsCovered(target)
        guard phase == .active || phase == .finishing, covered != isCovered else { return covered }
        isCovered = covered
        // The pointer may have moved back onto the page while something else
        // was in front.
        if !covered, autoScrollActive { needsPointerPlacement = true }
        if currentStatus != statusMessage {
            statusMessage = currentStatus
            onProgressChanged?()
        }
        return covered
    }

    private var currentStatus: String? {
        Self.status(covered: isCovered, lost: reportIsLost, note: autoScrollNote)
    }

    /// The HUD's status line, most pressing first.
    static func status(covered: Bool, lost: Bool, note: String?) -> String? {
        if covered { return L("Another window is in front of the capture — bring it back to continue") }
        if lost { return L("Scrolled too fast — scroll back a little") }
        return note
    }

    /// Runs blocking Accessibility calls away from the main thread.
    private func offMain<T>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
        }
    }

    // MARK: - Frame capture

    private func prepareExclusionCapture() async -> (SCContentFilter, SCStreamConfiguration)? {
        guard #available(macOS 14.0, *) else { return nil }
        // macshot's panels were just ordered in; give the shareable-content
        // list a moment to include them, or they'd show up in every frame.
        let onScreen = Set((CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
            .compactMap { ($0[kCGWindowNumber as String] as? Int).map { CGWindowID($0) } })
        let wanted = Set(excludedWindowIDs).intersection(onScreen)
        var content: SCShareableContent?
        for attempt in 0..<3 {
            guard let fetched = try? await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: true) else { return nil }
            content = fetched
            let listed = Set(fetched.windows.map { CGWindowID($0.windowID) })
            if wanted.isSubset(of: listed) || attempt == 2 { break }
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        guard let content else { return nil }
        let screenID = screen.deviceDescription[
            NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        guard let display = content.displays.first(where: {
            screenID != nil && $0.displayID == screenID!
        }) ?? content.displays.first else { return nil }

        let excludedWindows = excludedWindowIDs.compactMap { windowID in
            content.windows.first { CGWindowID($0.windowID) == windowID }
        }
        let filter = CaptureExclusionStore.contentFilter(
            display: display,
            content: content,
            excludingWindows: excludedWindows)

        let localRect = CGRect(
            x: captureRect.minX - screen.frame.minX,
            y: screen.frame.maxY - captureRect.maxY,
            width: captureRect.width,
            height: captureRect.height)
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = localRect
        configuration.width = Int(localRect.width * backingScale)
        configuration.height = Int(localRect.height * backingScale)
        configuration.showsCursor = false
        configuration.captureResolution = .best
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.scalesToFit = false
        return (filter, configuration)
    }

    /// The first frame, once two grabs in a row agree (or after a short wait,
    /// for pages that never stop animating).
    private func captureFirstFrame(grabber: ScrollFrameGrabber,
                                   engine: ScrollCaptureEngine) async -> ScrollCaptureEngine.Report? {
        let deadline = now + 0.8
        var grabs = 0
        var reassertions = 0
        while phase == .starting {
            if let image = await grabber.grab() {
                guard phase == .starting else { return nil }
                let report = await engine.ingest(image, pointer: pointerRect(in: image), stitch: false)
                grabs += 1
                if (grabs >= 2 && report.isSettled) || now >= deadline {
                    // Another app can bring a window forward just as the focus
                    // was handed over (an app reacting to the change of active
                    // app, a click elsewhere). Hand it over again rather than
                    // start the page from the window in front.
                    if now < deadline, reassertions < 3, let target, await targetIsCovered(target) {
                        reassertions += 1
                        await focus(target, force: true)
                        grabs = 0
                        // Let the window come forward before looking again.
                        try? await Task.sleep(nanoseconds: 120_000_000)
                        continue
                    }
                    return await engine.beginWithLatest()
                }
            } else if now >= deadline {
                return nil
            }
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        return nil
    }

    private func apply(_ report: ScrollCaptureEngine.Report) {
        guard phase == .active else { return }
        if let preview = report.preview {
            let size = NSSize(width: report.outputPixelSize.width / backingScale,
                              height: report.outputPixelSize.height / backingScale)
            onPreviewUpdated?(NSImage(cgImage: preview, size: size))
        }
        var changed = false
        if report.outputPixelSize != .zero, report.outputPixelSize != stitchedPixelSize {
            stitchedPixelSize = report.outputPixelSize
            changed = true
        }
        if report.strips > 0, report.strips != stripCount {
            stripCount = report.strips
            changed = true
        }
        if case .scrolled = report.outcome { autoScrollNote = nil }
        reportIsLost = report.isLost
        let message = currentStatus
        if message != statusMessage {
            statusMessage = message
            changed = true
        }
        if changed { onProgressChanged?() }
        if report.outcome == .limitReached { stopSession() }
    }

    /// The mouse pointer's area in a grab (pixels, top-left origin) while it
    /// is over the selection, generous enough for the large accessibility
    /// pointer sizes. The stitcher keeps it out of the page.
    private func pointerRect(in image: CGImage) -> CGRect? {
        let mouse = NSEvent.mouseLocation
        // On the HUD it hovers nothing on the page, and the HUD isn't in the grab.
        guard captureRect.insetBy(dx: -40, dy: -40).contains(mouse),
              !(hudFrame()?.contains(mouse) ?? false) else { return nil }
        let scale = CGFloat(image.width) / max(1, captureRect.width)
        let x = (mouse.x - captureRect.minX) * scale, y = (captureRect.maxY - mouse.y) * scale
        // The hotspot is the arrow's tip: the pointer extends down and right.
        return CGRect(x: x - 8 * scale, y: y - 8 * scale, width: 48 * scale, height: 56 * scale)
    }

    // MARK: - Capture loop

    private func ensureLoop() {
        guard loopTask == nil, phase == .active else { return }
        loopTask = Task { [weak self] in
            await self?.runLoop()
        }
    }

    private func runLoop() async {
        defer { loopTask = nil }
        while phase == .active {
            if autoScrollActive {
                await autoScrollStep()
            } else {
                // Idle once the user has stopped scrolling and the page has
                // come to rest — or after a second regardless, for content that
                // never rests (video). The next scroll event starts it again.
                let quietFor = now - lastScrollActivity
                if quietFor > quietInterval && (lastGrabWasSettled || quietFor > settleTimeout) {
                    // Keep an eye on a covered target so the HUD clears once
                    // the captured window is back.
                    guard isCovered else { return }
                    _ = await refreshCoverage()
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    continue
                }
                await manualStep()
            }
        }
    }

    // MARK: - Manual scroll

    private func startManualScrollMonitors() {
        guard scrollMonitorGlobal == nil, scrollMonitorLocal == nil else { return }
        // Drags as well: that is how a scroll bar is moved.
        scrollMonitorGlobal = NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel, .leftMouseDragged]) { [weak self] event in
            self?.noteScrollActivity(event)
        }
        scrollMonitorLocal = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.noteScrollActivity(event)
            return event
        }
    }

    private func removeManualScrollMonitors() {
        if let m = scrollMonitorGlobal { NSEvent.removeMonitor(m); scrollMonitorGlobal = nil }
        if let m = scrollMonitorLocal  { NSEvent.removeMonitor(m); scrollMonitorLocal  = nil }
    }

    /// Whether `event` scrolls back up; nil when it doesn't scroll vertically.
    static func scrollsBack(_ event: NSEvent) -> Bool? {
        // A wheel's delta is how far the content moves down, with natural
        // scrolling already applied. A scroll bar follows the pointer, whose
        // delta is negative going up.
        let delta = event.type == .scrollWheel ? event.scrollingDeltaY : -event.deltaY
        return delta == 0 ? nil : delta > 0
    }

    private func noteScrollActivity(_ event: NSEvent) {
        guard phase == .active, !autoScrollActive else { return }
        if let back = Self.scrollsBack(event) { isScrollingBack = back }
        lastScrollActivity = now
        lastGrabWasSettled = false
        ensureLoop()
    }

    /// One grab while the user scrolls, stitched straight away: during a fast
    /// fling the page can pass a whole screen between two pauses.
    private func manualStep() async {
        guard let grabber, let engine else { return }
        let started = now
        guard let image = await grabber.grab() else {
            lastGrabWasSettled = true
            try? await Task.sleep(nanoseconds: 100_000_000)
            return
        }
        guard phase == .active else { return }
        let covered = await refreshCoverage()
        guard phase == .active else { return }
        let report = await engine.ingest(image, pointer: pointerRect(in: image), stitch: !covered,
                                         scrollingBack: isScrollingBack)
        guard phase == .active else { return }
        lastGrabWasSettled = report.isSettled
        apply(report)
        let remaining = manualInterval - (now - started)
        if remaining > 0 { try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
    }

    // MARK: - Auto-scroll

    func toggleAutoScroll() {
        guard phase == .active else { return }
        if autoScrollActive {
            stopAutoScroll(note: nil)
        } else if ScrollCaptureAccess.autoScroll == .missing {
            // The capture goes on with the user's scrolling. macOS shows its
            // own alert, with a button to System Settings.
            ScrollCaptureAccess.requestControl()
            showAutoScrollPermissionNote()
        } else {
            startAutoScroll()
        }
    }

    /// Says on the HUD that Auto Scroll needs the control permission. The
    /// note clears once the user scrolls.
    private func showAutoScrollPermissionNote() {
        autoScrollNote = Self.autoScrollPermissionNote
        statusMessage = currentStatus
        onProgressChanged?()
    }

    static var autoScrollPermissionNote: String {
        L("Auto Scroll needs permission to control other apps — allow macshot in Privacy & Security, or scroll manually")
    }

    /// Why Auto Scroll gave up on a window that never moved: the permission,
    /// if events can't reach other apps (macOS 27.3's grant for chosen apps
    /// passes the Accessibility check but not posted events).
    static func cannotScrollNote(canControlApps: Bool) -> String {
        canControlApps ? L("Auto Scroll can't scroll this window — scroll manually") : autoScrollPermissionNote
    }

    private func startAutoScroll() {
        removeManualScrollMonitors()
        isScrollingBack = false
        autoScrollActive = true
        autoScrollNote = nil
        planner = AutoScrollPlanner(viewportPixels: viewportPixels, scale: backingScale, speed: autoScrollSpeed)
        needsPointerPlacement = true
        statusMessage = currentStatus
        onProgressChanged?()
        ensureLoop()
    }

    private func stopAutoScroll(note: String?) {
        autoScrollActive = false
        planner = nil
        autoScrollNote = note
        statusMessage = currentStatus
        startManualScrollMonitors()
        onProgressChanged?()
    }

    /// Where Auto Scroll's events land in the selection (global, top-left
    /// origin): in the upper part, away from where new rows come in.
    static func autoScrollEventLocation(in selection: CGRect) -> CGPoint {
        CGPoint(x: selection.midX, y: selection.minY + selection.height * 0.35)
    }

    /// Where the pointer goes before Auto Scroll steps, or nil to leave it.
    /// All global, top-left origin; `window` is the captured window's frame,
    /// if it's known, and the selection stands in for it otherwise.
    ///
    /// Auto Scroll's events are aimed at the selection, not at the pointer,
    /// and on the page the pointer would hover whatever scrolls under it: a
    /// link's preview card (Wikipedia) or a hover menu then covers rows being
    /// captured, until the matcher loses the page. So a pointer over the
    /// captured window goes onto the HUD, next to Stop; anywhere else it stays.
    static func autoScrollPointerPlacement(pointer: CGPoint, selection: CGRect,
                                           window: CGRect?, hud: CGRect?) -> CGPoint? {
        guard (window ?? selection).contains(pointer), let hud, !hud.contains(pointer) else { return nil }
        return CGPoint(x: hud.minX + min(40, hud.width / 4), y: hud.midY)
    }

    private func autoScrollStep() async {
        guard let grabber, let engine, var stepPlanner = planner else { return }
        if await refreshCoverage() {
            // Scroll events go to the window under the pointer: wait for the
            // captured window to come back rather than scroll the one in front.
            try? await Task.sleep(nanoseconds: 250_000_000)
            return
        }
        guard phase == .active, autoScrollActive else { return }
        if needsPointerPlacement {
            needsPointerPlacement = false
            if let place = Self.autoScrollPointerPlacement(
                pointer: ScrollCaptureInput.pointerLocation, selection: captureRectCG,
                window: target?.bounds, hud: hudFrame().map(globalRect)) {
                ScrollCaptureInput.movePointer(to: place)
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard phase == .active, autoScrollActive else { return }
            }
        }
        let step = stepPlanner.nextStep()
        planner = stepPlanner
        ScrollCaptureInput.postScroll(step, at: Self.autoScrollEventLocation(in: captureRectCG))
        await waitForSettledContent(grabber: grabber, engine: engine)
        guard phase == .active, autoScrollActive else { return }
        // Something may have come in front while the page moved.
        let coveredNow = await refreshCoverage()
        guard !coveredNow, phase == .active, autoScrollActive else { return }
        let report = await engine.stitchLatest()
        guard phase == .active, autoScrollActive else { return }
        apply(report)
        guard phase == .active, autoScrollActive, var current = planner else { return }
        let decision = current.record(report.outcome ?? .unchanged)
        current.limitViewport(to: report.scrollingHeight)
        planner = current
        switch decision {
        case .keepGoing:
            break
        case .reachedEnd:
            stopSession()
        case .cannotScroll:
            stopAutoScroll(note: Self.cannotScrollNote(canControlApps: ScrollCaptureAccess.canControlApps))
        }
    }

    /// Waits for the page to stop moving after a step: two grabs in a row
    /// agree, once motion was seen (or long enough that none is coming).
    private func waitForSettledContent(grabber: ScrollFrameGrabber, engine: ScrollCaptureEngine) async {
        let started = now
        var sawMotion = false
        try? await Task.sleep(nanoseconds: 40_000_000)
        while phase == .active && autoScrollActive {
            if let image = await grabber.grab() {
                guard phase == .active, autoScrollActive else { return }
                let report = await engine.ingest(image, pointer: pointerRect(in: image), stitch: false)
                if !report.isSettled {
                    sawMotion = true
                } else if sawMotion || now - started >= 0.35 {
                    return
                }
            }
            if now - started >= 1.5 { return }
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
    }
}
