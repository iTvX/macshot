import Cocoa

/// The button used throughout macshot's floating panels.
///
/// One view with a few shapes, so hover, press, keyboard focus and accessibility
/// behave the same everywhere. It reports clicks from inactive windows too: panels
/// never take focus from the app being captured.
final class PanelButton: NSView {

    enum Shape {
        /// Glyph above a title and an optional detail line; fills a grid cell.
        case tile
        /// Glyph, title and a trailing detail on one filled row.
        case row
        /// Glyph and title without a resting surface.
        case link
        /// Glyph only.
        case icon
    }

    let shape: Shape
    var title: String { didSet { needsDisplay = true } }
    /// Shortcut or other secondary text.
    var detail: String? { didSet { needsDisplay = true } }
    var symbols: [String] { didSet { needsDisplay = true } }
    /// Drawn instead of a symbol when set (a template drawn in the content colour).
    var customGlyph: ((CGFloat, NSColor) -> NSImage?)?
    /// Links: the title gives way to the glyph when space runs out.
    var showsTitle = true { didSet { needsDisplay = true } }
    /// Glyph colour; the content colour when nil.
    var glyphColor: NSColor?
    /// Filled with the accent colour: the one action a surface is mainly for.
    var isPrimary = false { didSet { needsDisplay = true } }
    var isOn = false { didSet { if oldValue != isOn { needsDisplay = true } } }
    var isEnabled = true { didSet { alphaValue = isEnabled ? 1 : 0.4 } }
    /// Shows a small chevron that opens more options, as right-click does.
    var onOptions: ((NSView) -> Void)? { didSet { needsDisplay = true } }
    var onPress: (() -> Void)?
    /// Keyboard focus moved here (panels track one focused control).
    var isFocused = false { didSet { if oldValue != isFocused { needsDisplay = true } } }

    private var isHovered = false { didSet { if oldValue != isHovered { needsDisplay = true } } }
    private var isPressed = false { didSet { if oldValue != isPressed { needsDisplay = true } } }
    private var tracking: NSTrackingArea?

    init(_ shape: Shape, title: String, symbols: [String], detail: String? = nil, onPress: (() -> Void)? = nil) {
        self.shape = shape
        self.title = title
        self.symbols = symbols
        self.detail = detail
        self.onPress = onPress
        super.init(frame: .zero)
        toolTip = shape == .icon ? title : nil
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var titleFont: NSFont {
        shape == .link ? (hasGlyph ? Theme.Font.link : Theme.Font.note) : Theme.Font.tile
    }

    /// Width that shows the whole title (rows and links).
    var naturalWidth: CGFloat {
        let text = ceil((title as NSString).size(withAttributes: [.font: titleFont]).width)
        switch shape {
        case .icon: return 26
        case .link: return hasGlyph ? 8 + 16 + 6 + text + 8 : 6 + text + 14
        case .row:
            let extra = detail.map { ceil(($0 as NSString).size(withAttributes: [.font: Theme.Font.shortcut]).width) + 8 } ?? 0
            return 10 + 18 + 7 + text + extra + 10
        case .tile: return max(72, text + 12)
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let radius = shape == .tile || shape == .row ? Theme.Radius.card : Theme.Radius.control
        let surface = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        let accent = Theme.accent
        let content: NSColor
        if isPrimary {
            content = Theme.foreground(on: accent)
            accent.setFill()
            surface.fill()
            if isHovered || isPressed {
                NSColor.black.withAlphaComponent(isPressed ? 0.18 : 0.07).setFill()
                surface.fill()
            }
        } else if isOn {
            content = accent
            accent.withAlphaComponent(isPressed ? 0.28 : (isHovered ? 0.22 : 0.15)).setFill()
            surface.fill()
        } else {
            content = .labelColor
            switch shape {
            case .tile, .row: Theme.fill(hovered: isHovered, pressed: isPressed).setFill()
            case .link, .icon: Theme.hoverFill(hovered: isHovered, pressed: isPressed).setFill()
            }
            surface.fill()
        }

        switch shape {
        case .tile: drawTile(content)
        case .row, .link: drawRow(content)
        case .icon: glyph(size: 13, color: glyphColor ?? secondary(content))?.drawCentered(in: bounds)
        }

        if isFocused {
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: radius - 1, yRadius: radius - 1)
            ring.lineWidth = 2
            (isPrimary ? content.withAlphaComponent(0.75) : accent).setStroke()
            ring.stroke()
        }
    }

    private func secondary(_ content: NSColor) -> NSColor {
        isPrimary || isOn ? content.withAlphaComponent(0.75) : Theme.secondaryText
    }

    private var hasGlyph: Bool { !symbols.isEmpty || customGlyph != nil }

    private func glyph(size: CGFloat, color: NSColor) -> NSImage? {
        customGlyph?(size, color) ?? Theme.symbol(symbols, size: size, weight: .medium, color: color)
    }

    private func drawTile(_ content: NSColor) {
        let hasDetail = !(detail ?? "").isEmpty
        let textWidth = bounds.width - 10
        let wraps = ceil((title as NSString).size(withAttributes: [.font: Theme.Font.tile]).width) > textWidth
        let font = wraps ? Self.fittingFont(for: title, width: textWidth) : Theme.Font.tile
        let glyphHeight: CGFloat = 22, titleHeight: CGFloat = wraps ? 30 : 15, detailHeight: CGFloat = hasDetail ? 14 : 0
        let gap: CGFloat = wraps ? 3 : 6
        let total = glyphHeight + gap + titleHeight + (hasDetail ? 1 + detailHeight : 0)
        var y = ((bounds.height - total) / 2).rounded()
        glyph(size: 17, color: glyphColor ?? content)?
            .drawCentered(in: NSRect(x: 0, y: y, width: bounds.width, height: glyphHeight))
        y += glyphHeight + gap
        draw(title, font: font, color: content, alignment: .center,
             in: NSRect(x: 5, y: y, width: textWidth, height: titleHeight), wraps: wraps)
        if hasDetail, let detail {
            y += titleHeight + 1
            draw(detail, font: Theme.Font.shortcut, color: secondary(content), alignment: .center,
                 in: NSRect(x: 5, y: y, width: bounds.width - 10, height: detailHeight))
        }
        if onOptions != nil {
            Theme.symbol("chevron.down", size: 8, weight: .bold, color: secondary(content))?
                .drawCentered(in: optionsRect)
        }
    }

    /// Smaller type for titles that would break mid-word or need a third line.
    private static func fittingFont(for title: String, width: CGFloat) -> NSFont {
        let words = title.split(separator: " ").map { String($0) as NSString }
        var size = Theme.Font.tile.pointSize
        while size > 10 {
            let font = NSFont.systemFont(ofSize: size, weight: .medium)
            let height = (title as NSString).boundingRect(with: NSSize(width: width, height: 200), options: .usesLineFragmentOrigin,
                                                          attributes: [.font: font]).height
            if height <= 31, words.allSatisfy({ ceil($0.size(withAttributes: [.font: font]).width) <= width }) { return font }
            size -= 0.5
        }
        return Theme.Font.tile  // languages without spaces wrap anywhere
    }

    private func drawRow(_ content: NSColor) {
        guard showsTitle else {
            glyph(size: 13, color: glyphColor ?? secondary(content))?.drawCentered(in: bounds)
            return
        }
        guard hasGlyph else {
            // A quiet "see all" link: text and a chevron.
            let chevron = NSRect(x: bounds.maxX - 14, y: 0, width: 10, height: bounds.height)
            Theme.symbol("chevron.right", size: 8, weight: .semibold, color: secondary(content))?.drawCentered(in: chevron)
            draw(title, font: titleFont, color: secondary(content), alignment: .right,
                 in: NSRect(x: 2, y: 0, width: max(0, chevron.minX - 3), height: bounds.height), centred: true)
            return
        }
        let inset: CGFloat = shape == .row ? 10 : 8
        let slot: CGFloat = shape == .row ? 18 : 16
        glyph(size: shape == .row ? 14 : 13, color: glyphColor ?? (shape == .link ? secondary(content) : content))?
            .drawCentered(in: NSRect(x: inset, y: 0, width: slot, height: bounds.height))
        var trailing = bounds.maxX - inset
        if let detail, !detail.isEmpty {
            let width = ceil((detail as NSString).size(withAttributes: [.font: Theme.Font.shortcut]).width)
            trailing -= width
            draw(detail, font: Theme.Font.shortcut, color: secondary(content), alignment: .right,
                 in: NSRect(x: trailing, y: 0, width: width + 1, height: bounds.height), centred: true)
            trailing -= 8
        }
        let x = inset + slot + (shape == .row ? 7 : 6)
        draw(title, font: titleFont, color: content, alignment: .left,
             in: NSRect(x: x, y: 0, width: max(0, trailing - x), height: bounds.height), centred: true)
    }

    private func draw(_ text: String, font: NSFont, color: NSColor, alignment: NSTextAlignment,
                      in rect: NSRect, centred: Bool = false, wraps: Bool = false) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        var target = rect
        if centred {
            let height = ceil((text as NSString).size(withAttributes: attributes).height)
            target = NSRect(x: rect.minX, y: ((rect.height - height) / 2).rounded(), width: rect.width, height: height)
        }
        (text as NSString).draw(with: target, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                attributes: attributes)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // MARK: Events

    private var optionsRect: NSRect {
        onOptions == nil ? .zero : NSRect(x: bounds.maxX - 20, y: 2, width: 18, height: 18)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }
    override func mouseEntered(with event: NSEvent) { NSCursor.arrow.set(); isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = bounds.contains(convert(event.locationInWindow, from: nil))
    }
    override func mouseUp(with event: NSEvent) {
        let pressed = isPressed
        isPressed = false
        let point = convert(event.locationInWindow, from: nil)
        guard isEnabled, pressed, bounds.contains(point) else { return }
        if optionsRect.contains(point) { onOptions?(self) } else { press() }
    }
    override func rightMouseDown(with event: NSEvent) {
        guard isEnabled, let onOptions else { super.rightMouseDown(with: event); return }
        onOptions(self)
    }

    func press() { if isEnabled { onPress?() } }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { title }
    override func accessibilityHelp() -> String? { detail }
    override func accessibilityValue() -> Any? { isOn ? 1 : nil }
    override func isAccessibilityEnabled() -> Bool { isEnabled }
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, onPress != nil else { return false }
        press()
        return true
    }
    override func accessibilityPerformShowMenu() -> Bool {
        guard isEnabled, let onOptions else { return false }
        onOptions(self)
        return true
    }
}

/// A compact row of mutually exclusive choices ("None 3 5 10 30").
final class PanelSegments: NSView {
    private let labels: [String]
    private let accessibilityLabels: [String]
    private(set) var selectedIndex: Int
    var onChange: ((Int) -> Void)?
    var isFocused = false { didSet { if oldValue != isFocused { needsDisplay = true } } }
    private var hoveredIndex: Int? { didSet { if oldValue != hoveredIndex { needsDisplay = true } } }
    private var tracking: NSTrackingArea?
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)

    init(labels: [String], accessibilityLabels: [String]? = nil, selectedIndex: Int) {
        self.labels = labels
        self.accessibilityLabels = accessibilityLabels ?? labels
        self.selectedIndex = selectedIndex
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var widths: [CGFloat] {
        labels.map { max(26, ceil(($0 as NSString).size(withAttributes: [.font: Self.font]).width) + 14) }
    }
    var naturalSize: NSSize { NSSize(width: widths.reduce(4, +), height: 22) }

    private func segmentRects() -> [NSRect] {
        var x: CGFloat = 2
        return widths.map { width in
            defer { x += width }
            return NSRect(x: x, y: 2, width: width, height: bounds.height - 4)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.fill().setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.control, yRadius: Theme.Radius.control).fill()
        for (index, rect) in segmentRects().enumerated() {
            let selected = index == selectedIndex
            if selected || index == hoveredIndex {
                (selected ? Theme.accent : NSColor.labelColor.withAlphaComponent(0.08)).setFill()
                NSBezierPath(roundedRect: rect, xRadius: Theme.Radius.control - 2, yRadius: Theme.Radius.control - 2).fill()
            }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: Self.font,
                .foregroundColor: selected ? Theme.foreground(on: Theme.accent) : Theme.secondaryText]
            let size = (labels[index] as NSString).size(withAttributes: attributes)
            (labels[index] as NSString).draw(
                at: NSPoint(x: (rect.midX - size.width / 2).rounded(), y: (rect.midY - size.height / 2).rounded()),
                withAttributes: attributes)
        }
        if isFocused {
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                    xRadius: Theme.Radius.control, yRadius: Theme.Radius.control)
            ring.lineWidth = 2
            Theme.accent.setStroke()
            ring.stroke()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func select(_ index: Int) {
        guard labels.indices.contains(index), index != selectedIndex else { return }
        selectedIndex = index
        needsDisplay = true
        onChange?(index)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private func index(at event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        return segmentRects().firstIndex { $0.contains(point) }
    }
    override func mouseMoved(with event: NSEvent) { hoveredIndex = index(at: event) }
    override func mouseExited(with event: NSEvent) { hoveredIndex = nil }
    override func mouseDown(with event: NSEvent) { if let index = index(at: event) { select(index) } }
    override func mouseDragged(with event: NSEvent) { if let index = index(at: event) { select(index) } }

    // MARK: Accessibility — one radio button per choice

    override func accessibilityChildren() -> [Any]? {
        segmentRects().enumerated().map { index, rect in
            let element = SegmentElement()
            element.setAccessibilityParent(self)
            element.setAccessibilityRole(.radioButton)
            element.setAccessibilityLabel(accessibilityLabels[index])
            element.setAccessibilityValue(index == selectedIndex ? 1 : 0)
            element.setAccessibilityFrameInParentSpace(NSRect(x: rect.minX, y: bounds.height - rect.maxY,
                                                              width: rect.width, height: rect.height))
            element.onPress = { [weak self] in self?.select(index) }
            return element
        }
    }

    private final class SegmentElement: NSAccessibilityElement {
        var onPress: (() -> Void)?
        override func accessibilityPerformPress() -> Bool { onPress?(); return onPress != nil }
    }
}
