import Cocoa

/// Real NSView top bar for the editor window. Pinned to top of container.
/// Contains: pixel dimensions, crop/flip/add-capture buttons, zoom dropdown.
class EditorTopBarView: NSView {

    weak var overlayView: OverlayView?
    private var sizeLabel: NSTextField!
    private var tools: NSStackView!
    private var trailing: NSStackView!
    private var zoomButton: BarPillButton!
    private var doneButton: BarPillButton?
    var onDone: (() -> Void)?

    static let height: CGFloat = 40

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .minYMargin]  // pin to top, stretch width

        sizeLabel = NSTextField(labelWithString: "")
        sizeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)

        let crop = BarPillButton(title: L("Crop"), symbol: "crop", target: self, action: #selector(cropClicked))
        let flipH = makeIconButton("arrow.left.and.right.righttriangle.left.righttriangle.right", L("Flip Horizontal"), #selector(flipHClicked))
        let flipV = makeIconButton("arrow.up.and.down.righttriangle.up.righttriangle.down", L("Flip Vertical"), #selector(flipVClicked))
        let addCapture = BarPillButton(title: L("Add Capture"), symbol: "rectangle.badge.plus", target: self, action: #selector(addCaptureClicked))
        zoomButton = BarPillButton(title: "100%", target: self, action: #selector(zoomButtonClicked))
        zoomButton.showsChevron = true
        zoomButton.isQuiet = true
        zoomButton.toolTip = L("Zoom")
        for button in [crop, addCapture] { button.isQuiet = true; button.showsTitle = true }

        tools = NSStackView(views: [crop, flipH, flipV, addCapture])
        tools.spacing = 4
        trailing = NSStackView(views: [zoomButton])
        trailing.spacing = 8
        for view in [sizeLabel, tools, trailing] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        sizeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // Centred, but never under the zoom and Done buttons of a narrow window.
        let centred = tools.centerXAnchor.constraint(equalTo: centerXAnchor)
        centred.priority = .defaultHigh
        NSLayoutConstraint.activate([
            sizeLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            sizeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            sizeLabel.trailingAnchor.constraint(lessThanOrEqualTo: tools.leadingAnchor, constant: -8),
            centred,
            tools.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -8),
            tools.centerYAnchor.constraint(equalTo: centerYAnchor),
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func makeIconButton(_ symbol: String, _ title: String, _ action: Selector) -> BarPillButton {
        let button = BarPillButton(title: "", symbol: symbol, target: self, action: action)
        button.isQuiet = true
        button.toolTip = title
        button.setAccessibilityLabel(title)
        return button
    }

    override func draw(_ dirtyRect: NSRect) {
        ToolbarLayout.bgColor.withAlphaComponent(1).setFill()
        bounds.fill()
        ToolbarLayout.iconColor.withAlphaComponent(0.1).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
        needsDisplay = true
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            sizeLabel.textColor = ToolbarLayout.iconColor.withAlphaComponent(0.55)
        }
    }

    func updateSizeLabel(width: Int, height: Int) {
        sizeLabel.stringValue = "\(width) × \(height)"
    }

    func updateZoom(_ magnification: CGFloat) {
        zoomButton.title = "\(Int(magnification * 100))%"
    }

    // MARK: - Zoom dropdown

    @objc private func zoomButtonClicked() {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let zoomIn = NSMenuItem(title: L("Zoom In"), action: #selector(zoomInAction), keyEquivalent: "+")
        zoomIn.keyEquivalentModifierMask = .command
        zoomIn.target = self
        menu.addItem(zoomIn)

        let zoomOut = NSMenuItem(title: L("Zoom Out"), action: #selector(zoomOutAction), keyEquivalent: "-")
        zoomOut.keyEquivalentModifierMask = .command
        zoomOut.target = self
        menu.addItem(zoomOut)

        menu.addItem(.separator())

        let fitCanvas = NSMenuItem(title: L("Fit Canvas"), action: #selector(fitCanvasAction), keyEquivalent: "1")
        fitCanvas.keyEquivalentModifierMask = .command
        fitCanvas.target = self
        menu.addItem(fitCanvas)

        menu.addItem(.separator())

        let presets: [(String, CGFloat, String)] = [
            ("50%", 0.5, ""),
            ("100%", 1.0, "0"),
            ("200%", 2.0, ""),
        ]
        let currentMag = overlayView?.enclosingScrollView?.magnification ?? 1.0
        for (title, mag, key) in presets {
            let item = NSMenuItem(title: title, action: #selector(zoomPresetAction(_:)), keyEquivalent: key)
            if !key.isEmpty { item.keyEquivalentModifierMask = .command }
            item.target = self
            item.tag = Int(mag * 100)
            if abs(currentMag - mag) < 0.01 { item.state = .on }
            menu.addItem(item)
        }

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: zoomButton.bounds.height + 2), in: zoomButton)
    }

    @objc private func zoomInAction() {
        guard let sv = overlayView?.enclosingScrollView, let doc = sv.documentView else { return }
        let newMag = min(sv.maxMagnification, sv.magnification * 1.25)
        sv.setMagnification(newMag, centeredAt: NSPoint(x: doc.bounds.midX, y: doc.bounds.midY))
        updateZoom(newMag)
    }

    @objc private func zoomOutAction() {
        guard let sv = overlayView?.enclosingScrollView, let doc = sv.documentView else { return }
        let newMag = max(sv.minMagnification, sv.magnification / 1.25)
        sv.setMagnification(newMag, centeredAt: NSPoint(x: doc.bounds.midX, y: doc.bounds.midY))
        updateZoom(newMag)
    }

    @objc private func fitCanvasAction() {
        guard let sv = overlayView?.enclosingScrollView, let doc = sv.documentView else { return }
        let docUnscaledW = doc.frame.width / sv.magnification
        let docUnscaledH = doc.frame.height / sv.magnification
        guard docUnscaledW > 0, docUnscaledH > 0 else { return }
        let clipSize = sv.contentView.bounds.size
        let fitMag = min(clipSize.width / docUnscaledW, clipSize.height / docUnscaledH)
        let clamped = max(sv.minMagnification, min(sv.maxMagnification, fitMag))
        sv.magnification = clamped
        updateZoom(clamped)
    }

    @objc private func zoomPresetAction(_ sender: NSMenuItem) {
        let mag = CGFloat(sender.tag) / 100.0
        guard let sv = overlayView?.enclosingScrollView else { return }
        sv.magnification = mag
        updateZoom(mag)
    }

    // MARK: - Top bar actions

    /// Show a "Done" button for committing edits back to history.
    func showDoneButton() {
        guard doneButton == nil else { return }
        let btn = BarPillButton(title: L("Done"), symbol: "checkmark", target: self, action: #selector(doneClicked))
        btn.showsTitle = true
        btn.solidColor = ToolbarLayout.accentColor
        trailing.addArrangedSubview(btn)
        doneButton = btn
    }

    /// Remove the Done button (used until the user makes an edit).
    func hideDoneButton() {
        doneButton?.removeFromSuperview()
        doneButton = nil
    }

    @objc private func doneClicked() { onDone?() }

    @objc private func cropClicked() {
        guard let ov = overlayView else { return }
        ov.currentTool = ov.currentTool == .crop ? .arrow : .crop
        ov.rebuildToolbarLayout()
        ov.needsDisplay = true
    }

    @objc private func flipHClicked() { overlayView?.flipImageHorizontally() }
    @objc private func flipVClicked() { overlayView?.flipImageVertically() }
    @objc private func addCaptureClicked() { overlayView?.overlayDelegate?.overlayViewDidRequestAddCapture() }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }
}
