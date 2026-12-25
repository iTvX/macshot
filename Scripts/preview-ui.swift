import Cocoa

// Private gallery entry point: opens one surface of the app per launch so it can be
// photographed in either appearance and language. `Scripts/preview-ui.sh` copies this
// over main.swift in a temporary app with its own bundle ID, so production preferences,
// history and permissions are never touched.
//
//   macshot -scene settings.general -theme dark -appLanguage zh-Hans

/// Draw controls as they look in a focused window without taking focus from the user.
extension NSWindow {
    @objc func preview_yes() -> Bool { true }
    static func previewAlwaysLooksActive() {
        guard let yes = class_getInstanceMethod(NSWindow.self, #selector(preview_yes)) else { return }
        for name in ["hasKeyAppearance", "hasMainAppearance", "_hasActiveAppearance", "_hasActiveControls",
                     "_hasActiveAppearanceIgnoringKeyFocus"] {
            if let original = class_getInstanceMethod(NSWindow.self, NSSelectorFromString(name)) {
                method_setImplementation(original, method_getImplementation(yes))
            }
        }
    }
}

@MainActor
final class GalleryDelegate: NSObject, NSApplicationDelegate {
    private var keep: [Any] = []
    private let defaults = UserDefaults.standard

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSWindow.previewAlwaysLooksActive()
        switch defaults.string(forKey: "theme") {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("macshot-ui-preview-output", isDirectory: true)
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defaults.set(output.path, forKey: "saveDirectory")

        let scene = defaults.string(forKey: "scene") ?? "capture"
        let parts = scene.split(separator: ".").map(String.init)
        let detail = parts.count > 1 ? parts[1] : ""
        switch parts[0] {
        case "settings": showSettings(detail)
        case "menu":
            if detail == "empty" { ScreenshotHistory.shared.clear() } else { seedHistory() }
            after(1) {
                let controller = StatusPanelController(); self.keep.append(controller)
                let top = NSScreen.main!.visibleFrame.maxY
                controller.show(below: NSRect(x: 700, y: top, width: 34, height: 24), actions: StatusPanelActions())
            }
        case "capture", "small", "edge", "record": showCapture(parts[0], tool: detail)
        case "editor": DetachedEditorWindowController.open(image: Self.fixture(), tool: .arrow, disableBeautify: true)
        case "history": seedHistory(); after(1.2) { let c = HistoryOverlayController(); self.keep.append(c); c.show() }
        case "ocr":
            let controller = OCRResultController(
                text: "Make every detail clear.\nCapture. Annotate. Share.\n01 Choose your focus\n02 Add a clear annotation",
                image: Self.fixture())
            keep.append(controller); controller.show()
        case "thumbnail":
            let controller = FloatingThumbnailController(image: Self.fixture())
            keep.append(controller); controller.show(at: NSPoint(x: 900, y: 200), corner: .bottomRight)
        case "toast":
            let toast = UploadToastController(); keep.append(toast)
            toast.show(status: L("Uploading..."))
            if detail == "success" { after(0.5) { toast.showSuccess(link: "https://i.example.com/a1b2c3.png", deleteURL: "https://i.example.com/d/a1b2c3") } }
            if detail == "error" { after(0.5) { toast.showError(message: "The network connection was lost.") } }
        case "onboarding":
            let c = PermissionOnboardingController(); keep.append(c); c.show()
            // The terminal's own grant counts here and closes the window; showing it again
            // before each check keeps the first state up. "onboarding.granted" lets it pass.
            if detail == "granted" { c.onPermissionGranted = { c.window?.orderFrontRegardless() } }
            else { Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in c.show() } }
        case "video":
            // -video <path to an MP4 or GIF>
            guard let path = defaults.string(forKey: "video") else { fatalError("video needs -video <path>") }
            VideoEditorWindowController.open(url: URL(fileURLWithPath: path), deleteOnClose: false)
        case "scrollhud":
            let hud = ScrollCaptureHUDPanel(); keep.append(hud)
            hud.hudView.update(stripCount: 12, pixelSize: CGSize(width: 1640, height: 9280), backingScale: 2,
                               autoScrolling: detail == "auto")
            hud.hudView.layoutSubviews()
            hud.setFrame(NSRect(origin: NSPoint(x: 400, y: 400), size: hud.hudView.frame.size), display: true)
            hud.hudView.setFrameOrigin(.zero)
            hud.orderFrontRegardless()
        case "countdown":
            let view = CountdownView(frame: NSRect(x: 0, y: 0, width: 120, height: 120)); view.remaining = 3
            let panel = NSPanel(contentRect: NSRect(x: 500, y: 400, width: 120, height: 120), styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.isOpaque = false; panel.backgroundColor = .clear; panel.hidesOnDeactivate = false
            panel.contentView = view; keep.append(panel); panel.orderFrontRegardless()
        case "hud":
            let hud = RecordingHUDPanel(); keep.append(hud)
            hud.update(elapsedSeconds: 83)
            hud.positionOnScreen(relativeTo: NSRect(x: 300, y: 300, width: 600, height: 300), screen: NSScreen.main)
            hud.orderFrontRegardless()
        default: break
        }
        // ".hover" shows what appears under the pointer, without touching the real one.
        if detail == "hover" {
            after(scene.hasPrefix("history") ? 2 : 1) {
                for case let view? in NSApp.windows.filter(\.isVisible).map(\.contentView) { Self.hover(view) }
            }
        }
        after(0.2) { for window in NSApp.windows where window.isVisible { window.orderFrontRegardless() } }
    }

    private static func hover(_ view: NSView) {
        guard let window = view.window else { return }
        let point = NSPoint(x: 120, y: view.bounds.height - 110)
        if let moved = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0),
           let entered = NSEvent.enterExitEvent(with: .mouseEntered, location: point, modifierFlags: [], timestamp: 0,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) {
            for target in [view] + view.subviews {
                target.mouseEntered(with: entered)
                target.mouseMoved(with: moved)
            }
        }
    }

    private func after(_ seconds: Double, _ body: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated(body) }
    }

    private func showSettings(_ tab: String) {
        let controller = SettingsWindowController()
        keep.append(controller)
        controller.window?.orderFrontRegardless()
        controller.selectPage(tab.isEmpty ? "general" : tab)
        let scroll = defaults.double(forKey: "scroll")
        if scroll > 0 { after(0.3) { self.scrollDown(controller.window?.contentView, by: scroll) } }
    }

    private func scrollDown(_ view: NSView?, by points: Double) {
        guard let view else { return }
        if let scroll = view as? NSScrollView, let document = scroll.documentView, document.frame.height > scroll.frame.height {
            document.scroll(NSPoint(x: 0, y: document.isFlipped ? points : document.frame.height - scroll.frame.height - points))
        }
        view.subviews.forEach { scrollDown($0, by: points) }
    }

    private func showCapture(_ kind: String, tool: String) {
        let size = NSRect(x: 0, y: 0, width: 1200, height: 800)
        let window = NSWindow(contentRect: size, styleMask: [.borderless], backing: .buffered, defer: false)
        window.title = "capture"
        window.isReleasedWhenClosed = false
        let overlay = GalleryOverlay(frame: size)
        overlay.screenshotImage = Self.fixture()
        let tools: [String: AnnotationTool] = [
            "arrow": .arrow, "pencil": .pencil, "line": .line, "rectangle": .rectangle, "ellipse": .ellipse,
            "marker": .marker, "text": .text, "number": .number, "censor": .pixelate, "highlight": .highlight,
            "loupe": .loupe, "stamp": .stamp, "sampler": .colorSampler, "measure": .measure]
        overlay.currentTool = tools[tool] ?? .arrow
        overlay.isRecording = kind == "record"
        window.contentView = overlay
        switch kind {
        case "small": overlay.applySelection(NSRect(x: 540, y: 365, width: 120, height: 70))
        case "edge": overlay.applySelection(NSRect(x: 0, y: 0, width: 250, height: 180))
        default: overlay.applySelection(NSRect(x: 260, y: 210, width: 680, height: 400))
        }
        overlay.rebuildToolbarLayout()
        keep.append(window)
        window.center(); window.orderFrontRegardless()
        if tool == "beautify" {
            after(0.3) { self.press(in: overlay) { if case .beautify = $0 { return true }; return false } }
        }
        if defaults.bool(forKey: "more") {
            after(0.3) { self.press(in: overlay) { if case .more = $0 { return true }; return false } }
        }
        if defaults.bool(forKey: "options") {
            after(0.3) { self.press(in: overlay) { if case .toolOptions = $0 { return true }; return false } }
        }
        if defaults.bool(forKey: "colors") {
            after(0.3) {
                for row in overlay.subviews.compactMap({ $0 as? ToolOptionsRowView }) {
                    for strip in row.subviews.compactMap({ $0 as? ColorSwatchStrip }) { strip.onOpenPicker?(strip) }
                }
            }
        }
    }

    private func press(in view: NSView, _ matches: (ToolbarButtonAction) -> Bool) {
        if let button = view as? ToolbarButtonView, matches(button.action) { button.onClick?(button.action); return }
        view.subviews.forEach { press(in: $0, matches) }
    }

    private func seedHistory() {
        guard ScreenshotHistory.shared.entries.isEmpty else { return }
        for index in 0..<7 { ScreenshotHistory.shared.add(image: Self.fixture(hue: CGFloat(index) / 7)) }
    }

    static func fixture(hue: CGFloat? = nil) -> NSImage {
        NSImage(size: NSSize(width: 1200, height: 800), flipped: false) { _ in
            let start = hue.map { NSColor(calibratedHue: $0, saturation: 0.35, brightness: 0.9, alpha: 1) }
                ?? NSColor(calibratedRed: 0.83, green: 0.88, blue: 0.94, alpha: 1)
            NSGradient(starting: start, ending: NSColor(calibratedRed: 0.93, green: 0.9, blue: 0.86, alpha: 1))!
                .draw(in: NSRect(x: 0, y: 0, width: 1200, height: 800), angle: 35)
            let card = NSRect(x: 260, y: 210, width: 680, height: 400)
            NSColor.white.setFill(); NSBezierPath(roundedRect: card, xRadius: 18, yRadius: 18).fill()
            func text(_ string: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor) {
                (string as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [
                    .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
            }
            let ink = NSColor(calibratedRed: 0.12, green: 0.18, blue: 0.27, alpha: 1)
            text("PRODUCT NOTES", 300, 558, 11, .semibold, .systemBlue)
            text("Make every detail clear.", 300, 502, 29, .semibold, ink)
            text("Capture. Annotate. Share.", 300, 468, 15, .regular, .gray)
            for (i, title) in ["Choose your focus", "Add a clear annotation", "Copy it anywhere"].enumerated() {
                let y = CGFloat(402 - i * 61)
                NSColor(calibratedWhite: 0.96, alpha: 1).setFill()
                NSBezierPath(roundedRect: NSRect(x: 300, y: y - 7, width: 600, height: 45), xRadius: 9, yRadius: 9).fill()
                text("0\(i + 1)", 316, y + 7, 12, .semibold, .systemBlue)
                text(title, 358, y + 5, 14, .medium, ink)
            }
            return true
        }
    }
}

@MainActor
final class GalleryOverlay: OverlayView {
    override var hasRecordingInputMonitoringPermission: Bool { true }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { GalleryDelegate() }
app.delegate = delegate
app.run()
