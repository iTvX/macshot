import Cocoa

/// Real NSView-based HUD for scroll capture. Hosted in its own NSPanel: the overlay
/// window is out of the way while the user scrolls the live app.
class ScrollCaptureHUDView: NSView {

    private let infoLabel = NSTextField(labelWithString: "")
    private let autoScrollButton = BarPillButton(title: L("Auto Scroll"), symbol: "arrow.down.to.line", target: nil, action: nil)
    private let stopButton = BarPillButton(title: L("Stop"), symbol: "stop.fill", target: nil, action: nil)

    var onStop: (() -> Void)?
    var onToggleAutoScroll: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        infoLabel.font = .systemFont(ofSize: 12, weight: .medium)
        infoLabel.textColor = ToolbarLayout.iconColor
        infoLabel.isEditable = false
        infoLabel.isBordered = false
        infoLabel.drawsBackground = false
        infoLabel.lineBreakMode = .byTruncatingTail
        addSubview(infoLabel)

        autoScrollButton.showsTitle = true
        autoScrollButton.target = self
        autoScrollButton.action = #selector(autoScrollClicked)
        addSubview(autoScrollButton)

        stopButton.showsTitle = true
        stopButton.solidColor = Theme.recording
        stopButton.target = self
        stopButton.action = #selector(stopClicked)
        addSubview(stopButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                 xRadius: ToolbarLayout.cornerRadius, yRadius: ToolbarLayout.cornerRadius)
        ToolbarLayout.bgColor.setFill()
        shape.fill()
        ToolbarLayout.iconColor.withAlphaComponent(0.12).setStroke()
        shape.stroke()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func update(stripCount: Int, pixelSize: CGSize, backingScale: CGFloat,
                maxScrollHeight: Int = 0, autoScrolling: Bool = false, status: String? = nil) {
        let pw = Int(pixelSize.width)
        let ph = Int(pixelSize.height)
        let ptW = Int(CGFloat(pw) / backingScale)
        let ptH = Int(CGFloat(ph) / backingScale)

        if let status, !status.isEmpty {
            // Something needs the user's attention (lost the page, auto-scroll
            // gave up): say so in place of the size.
            infoLabel.stringValue = status
            infoLabel.textColor = .systemOrange
        } else if ptW > 0 && ptH > 0 {
            infoLabel.stringValue = "\(L("Scroll Capture"))  ·  \(ptW)×\(ptH)"
            infoLabel.textColor = ToolbarLayout.iconColor
        } else {
            infoLabel.stringValue = L("Scroll Capture")
            infoLabel.textColor = ToolbarLayout.iconColor
        }

        updateAutoScrollState(autoScrolling)
        infoLabel.sizeToFit()
        layoutSubviews()
    }

    private func updateAutoScrollState(_ active: Bool) {
        autoScrollButton.title = active ? L("Scrolling...") : L("Auto Scroll")
        autoScrollButton.setAccessibilityLabel(autoScrollButton.title)
        autoScrollButton.symbol = active ? "pause.fill" : "arrow.down.to.line"
        autoScrollButton.state = active ? .on : .off
    }

    func layoutSubviews() {
        let barH: CGFloat = 40, pad: CGFloat = 8
        var x: CGFloat = 14
        let info = infoLabel.frame.size
        infoLabel.setFrameOrigin(NSPoint(x: x, y: ((barH - info.height) / 2).rounded()))
        x += ceil(info.width) + 12
        for button in [autoScrollButton, stopButton] {
            let width = button.naturalWidth
            button.frame = NSRect(x: x, y: (barH - 26) / 2, width: width, height: 26)
            x += width + 6
        }
        frame.size = NSSize(width: x - 6 + pad, height: barH)
        needsDisplay = true
    }

    @objc private func autoScrollClicked() {
        onToggleAutoScroll?()
    }

    @objc private func stopClicked() {
        onStop?()
    }

}

/// Floating panel that hosts the scroll capture HUD. Frames are composited from the
/// windows below it, so the HUD never shows up in the capture even when it has to sit
/// inside a full-height selection.
class ScrollCaptureHUDPanel: NSPanel {

    let hudView = ScrollCaptureHUDView()

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 40),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // Above the overlay window (which sits at NSWindow.Level(257)).
        // Must stay above 257 or the HUD gets hidden behind the overlay.
        level = NSWindow.Level(258)
        isMovableByWindowBackground = false
        hidesOnDeactivate = false

        let container = NSView()
        contentView = container
        container.addSubview(hudView)
    }

    // Never become key: clicking the HUD shouldn't steal focus from the app
    // underneath (matches RecordingHUDPanel). Buttons still work via the
    // nonactivating panel + acceptsFirstMouse.
    override var canBecomeKey: Bool { false }

    /// Where the HUD goes for a given selection.
    ///
    /// Below the selection when there's room, above it otherwise — and always
    /// on screen and clear of the camera housing. A full-height selection (the
    /// common case for scroll capture) leaves no room either side, and the
    /// fallback used to put the HUD at the very top of the display, where the
    /// notch swallowed the Auto Scroll and Stop buttons.
    ///
    /// `topInset` is the display's `safeAreaInsets.top`: 0 on a display with no
    /// notch, the height of the camera housing otherwise.
    static func hudFrame(size: NSSize,
                         selectionScreenRect selection: NSRect,
                         screenFrame: NSRect,
                         visibleFrame: NSRect,
                         topInset: CGFloat) -> NSRect {
        let margin: CGFloat = 4
        let gap: CGFloat = 6

        var y = selection.minY - size.height - gap
        if y < visibleFrame.minY + margin {
            y = selection.maxY + gap
        }

        // The highest the HUD may reach: below the notch band when there is
        // one, otherwise just under the menu bar.
        let topLimit = topInset > 0
            ? screenFrame.maxY - topInset - margin
            : visibleFrame.maxY - margin
        y = min(y, topLimit - size.height)
        y = max(y, visibleFrame.minY + margin)

        var x = selection.midX - size.width / 2
        x = max(visibleFrame.minX + margin, min(x, visibleFrame.maxX - size.width - margin))

        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    func position(relativeTo selectionRect: NSRect, in overlayWindow: NSWindow) {
        hudView.layoutSubviews()
        let hudSize = hudView.frame.size
        let selScreen = overlayWindow.convertToScreen(selectionRect)
        let screen = overlayWindow.screen ?? NSScreen.main

        let frame = Self.hudFrame(
            size: hudSize,
            selectionScreenRect: selScreen,
            screenFrame: screen?.frame ?? selScreen,
            visibleFrame: screen?.visibleFrame ?? selScreen,
            topInset: screen?.safeAreaInsets.top ?? 0)

        setFrame(frame, display: true)

        // Layout inside content view
        hudView.frame.origin = .zero
        contentView?.frame = NSRect(origin: .zero, size: frame.size)
    }
}
