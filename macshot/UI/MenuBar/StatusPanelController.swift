import Cocoa

/// Shows the menu bar panel under the status item.
///
/// It is a non-activating panel rather than an `NSMenu`: the app being captured stays
/// in front, no menu tracking loop runs on the main thread, and the panel opens above
/// fullscreen Spaces on macOS 27, where native status-item menus can open behind (#511).
@MainActor
final class StatusPanelController {

    private final class PanelWindow: NSPanel {
        var onKey: ((NSEvent) -> Bool)?
        var onCancel: (() -> Void)?
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
        override func cancelOperation(_ sender: Any?) { onCancel?() }
        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 { onCancel?(); return }
            if onKey?(event) != true { super.keyDown(with: event) }
        }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            onKey?(event) == true || super.performKeyEquivalent(with: event)
        }
    }

    private var window: PanelWindow?
    private var monitors: [Any] = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private weak var button: NSStatusBarButton?

    var isOpen: Bool { window != nil }

    func toggle(from button: NSStatusBarButton, actions: StatusPanelActions) {
        if isOpen { close() } else { open(from: button, actions: actions) }
    }

    func open(from button: NSStatusBarButton, actions: StatusPanelActions) {
        guard let anchor = Self.screenFrame(of: button) else { return }
        self.button = button
        show(below: anchor, actions: actions)
        button.highlight(true)
    }

    /// `anchor` is the status item in screen coordinates.
    func show(below anchor: NSRect, actions: StatusPanelActions) {
        close()
        let content = StatusPanelView(actions: actions, entries: ScreenshotHistory.shared.entries) { [weak self] action in
            self?.close()
            // One run-loop turn lets the window server drop the panel first.
            DispatchQueue.main.async(execute: action)
        }
        let size = content.frame.size
        let panel = PanelWindow(contentRect: NSRect(origin: .zero, size: size),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .none

        let surface = PanelSurfaceView(frame: NSRect(origin: .zero, size: size))
        content.autoresizingMask = [.width, .height]
        surface.addSubview(content)
        panel.contentView = surface
        panel.onKey = { [weak content] in content?.handleKey($0) ?? false }
        panel.onCancel = { [weak self] in self?.close() }
        panel.setFrameOrigin(Self.origin(for: size, below: anchor, in: Self.screen(for: anchor)))
        window = panel
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.makeFirstResponder(content)
        installDismissal()
    }

    func close() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        observers.forEach { $0.0.removeObserver($0.1) }
        observers = []
        button?.highlight(false)
        button = nil
        window?.orderOut(nil)
        window?.close()
        window = nil
    }

    // MARK: - Placement

    private static func screenFrame(of button: NSStatusBarButton) -> NSRect? {
        button.window.map { $0.convertToScreen(button.convert(button.bounds, to: nil)) }
    }

    private static func screen(for anchor: NSRect) -> NSScreen? {
        let point = NSPoint(x: anchor.midX, y: anchor.midY)
        return NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.preferred
    }

    static func origin(for size: NSSize, below anchor: NSRect, in screen: NSScreen?) -> NSPoint {
        origin(for: size, below: anchor, visible: screen?.visibleFrame ?? anchor.insetBy(dx: -size.width, dy: -size.height))
    }

    /// Centred under the status item, kept on screen.
    static func origin(for size: NSSize, below anchor: NSRect, visible: NSRect) -> NSPoint {
        let margin: CGFloat = 8
        let x = max(visible.minX + margin, min(anchor.midX - size.width / 2, visible.maxX - size.width - margin))
        let y = max(visible.minY + margin, anchor.minY - 6 - size.height)
        return NSPoint(x: x.rounded(), y: y.rounded())
    }

    // MARK: - Dismissal

    private func installDismissal() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        func handle() {
            guard let window else { return }
            let location = NSEvent.mouseLocation
            if window.frame.contains(location) { return }
            // The status item's own click toggles the panel when it is released.
            if let button, let frame = Self.screenFrame(of: button), frame.contains(location) { return }
            close()
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { event in
            MainActor.assumeIsolated { handle() }
            return event
        }) { monitors.append(monitor) }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { _ in
            MainActor.assumeIsolated { handle() }
        }) { monitors.append(monitor) }

        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification)
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didActivateApplicationNotification)
        observe(.default, NSApplication.didChangeScreenParametersNotification)
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }))
    }
}

/// Rounded, blurred backing of a free-standing panel.
final class PanelSurfaceView: NSVisualEffectView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .menu
        blendingMode = .behindWindow
        state = .active
        let radius = Theme.Radius.panel
        let edge = radius * 2 + 1
        let mask = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        maskImage = mask
        // The menu material alone takes on whatever is behind it; a wash of the window
        // colour keeps labels readable over busy wallpapers.
        let wash = PanelWashView(frame: bounds)
        wash.autoresizingMask = [.width, .height]
        addSubview(wash)
    }
    required init?(coder: NSCoder) { fatalError() }
}

private final class PanelWashView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.withAlphaComponent(0.55).setFill()
        bounds.fill()
        // A light edge separates the panel from dark windows beneath it.
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                xRadius: Theme.Radius.panel, yRadius: Theme.Radius.panel)
        Theme.hairline.setStroke()
        edge.stroke()
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
