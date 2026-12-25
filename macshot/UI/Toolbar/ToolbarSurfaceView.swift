import Cocoa

/// The shared floating surface of the bar, the options row and the size pill.
///
/// The bar and its options row read as one card: each names the edge the other is
/// attached to, which keeps that edge square and unstroked, and the bar casts the
/// shadow for both.
class ToolbarSurfaceView: NSView {
    enum JoinedEdge { case none, top, bottom }

    /// The edge another surface is attached to, and how tall that surface is.
    private(set) var joinedEdge = JoinedEdge.none
    private var joinedExtent: CGFloat = 0
    var castsShadow = true { didSet { layer?.shadowOpacity = castsShadow ? 0.2 : 0 } }

    func join(_ edge: JoinedEdge, extent: CGFloat = 0) {
        guard edge != joinedEdge || abs(extent - joinedExtent) > 0.5 else { return }
        joinedEdge = edge
        joinedExtent = extent
        updateShadowPath()
        needsDisplay = true
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        appearance = ToolbarLayout.appearance
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.2
        layer?.shadowRadius = 14
        layer?.shadowOffset = CGSize(width: 0, height: -4)
    }
    required init?(coder: NSCoder) { fatalError() }

    // An explicit shadow path keeps moving surfaces cheap (no offscreen shadow pass).
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateShadowPath()
    }

    private func updateShadowPath() {
        let radius = min(ToolbarLayout.cornerRadius, bounds.height / 2)
        var card = CGRect(origin: .zero, size: bounds.size)
        if joinedEdge != .none { card.size.height += joinedExtent }
        if joinedEdge == .bottom { card.origin.y -= joinedExtent }
        layer?.shadowPath = CGPath(roundedRect: card, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        bounds.clip()
        // A joined edge runs past the bounds, so its corners and outline fall outside.
        var card = bounds.insetBy(dx: 0.5, dy: 0.5)
        let overrun = ToolbarLayout.cornerRadius + 1
        if joinedEdge != .none { card.size.height += overrun }
        if joinedEdge == .bottom { card.origin.y -= overrun }
        let shape = NSBezierPath(roundedRect: card, xRadius: ToolbarLayout.cornerRadius, yRadius: ToolbarLayout.cornerRadius)
        ToolbarLayout.bgColor.setFill()
        shape.fill()
        ToolbarLayout.iconColor.withAlphaComponent(0.13).setStroke()
        shape.lineWidth = 0.5
        shape.stroke()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
