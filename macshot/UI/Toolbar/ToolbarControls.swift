import Cocoa

/// Controls of the tool options row, drawn with the toolbar palette so they match the
/// bar in light, dark and custom colours. Native controls only follow the system accent
/// and bezel styles, which vary between macOS versions.
enum BarControl {
    static let height: CGFloat = 24
    static let radius: CGFloat = 6
    static let font = NSFont.systemFont(ofSize: 11, weight: .medium)

    static func fill(on: Bool, hovered: Bool, pressed: Bool) -> NSColor {
        if on { return ToolbarLayout.accentColor.withAlphaComponent(pressed ? 0.28 : 0.17) }
        return ToolbarLayout.iconColor.withAlphaComponent(pressed ? 0.17 : (hovered ? 0.12 : 0.065))
    }

    static func tinted(_ image: NSImage, _ color: NSColor) -> NSImage {
        let resolved = color.usingColorSpace(.sRGB) ?? color
        return NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            resolved.setFill()
            rect.fill(using: .sourceIn)
            return true
        }
    }

    static func chevron(in rect: NSRect, color: NSColor) {
        Theme.symbol("chevron.down", size: 8, weight: .semibold, color: color)?.drawCentered(in: rect)
    }
}

/// Mutually exclusive choices. Collapsed, it becomes a pop-up showing the current one,
/// so tools with many options still fit on one line.
final class BarSegments: NSControl {
    struct Item {
        var image: NSImage?
        var label: String?
        var toolTip: String?
        var isEnabled = true
    }

    private(set) var items: [Item]
    var isCollapsed = false { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var selectedSegment: Int = -1 { didSet { if oldValue != selectedSegment { needsDisplay = true } } }
    private var hovered: Int? { didSet { if oldValue != hovered { needsDisplay = true } } }
    private var tracking: NSTrackingArea?

    init(_ items: [Item], selected: Int, target: AnyObject?, action: Selector) {
        self.items = items
        super.init(frame: .zero)
        self.target = target
        self.action = action
        selectedSegment = selected
        setAccessibilityRole(.radioGroup)
        setAccessibilityElement(true)
    }

    convenience init(labels: [String], selected: Int, target: AnyObject?, action: Selector) {
        self.init(labels.map { Item(label: $0) }, selected: selected, target: target, action: action)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setEnabled(_ enabled: Bool, forSegment index: Int) {
        items[index].isEnabled = enabled
        needsDisplay = true
    }

    private func width(of item: Item) -> CGFloat {
        if let image = item.image { return max(28, image.size.width + 8) }
        return max(28, ceil(((item.label ?? "") as NSString).size(withAttributes: [.font: BarControl.font]).width) + 14)
    }

    override var intrinsicContentSize: NSSize {
        if isCollapsed { return NSSize(width: (items.map(width).max() ?? 28) + 16, height: BarControl.height) }
        return NSSize(width: items.map(width).reduce(0, +) + 4, height: BarControl.height)
    }

    private func rects() -> [NSRect] {
        var x: CGFloat = 2
        return items.map { item in
            let width = width(of: item)
            defer { x += width }
            return NSRect(x: x, y: 2, width: width, height: bounds.height - 4)
        }
    }

    private func draw(_ item: Item, in rect: NSRect, color: NSColor) {
        let color = item.isEnabled ? color : color.withAlphaComponent(0.25)
        if let image = item.image {
            BarControl.tinted(image, color).drawCentered(in: rect)
        } else if let label = item.label {
            let attributes: [NSAttributedString.Key: Any] = [.font: BarControl.font, .foregroundColor: color]
            let size = (label as NSString).size(withAttributes: attributes)
            (label as NSString).draw(at: NSPoint(x: (rect.midX - size.width / 2).rounded(),
                                                 y: (rect.midY - size.height / 2).rounded()), withAttributes: attributes)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let icon = ToolbarLayout.iconColor
        let shape = NSBezierPath(roundedRect: bounds, xRadius: BarControl.radius, yRadius: BarControl.radius)
        BarControl.fill(on: false, hovered: isCollapsed && hovered != nil, pressed: false).setFill()
        shape.fill()
        if isCollapsed {
            if items.indices.contains(selectedSegment) {
                draw(items[selectedSegment], in: NSRect(x: 2, y: 0, width: bounds.width - 16, height: bounds.height), color: icon)
            }
            BarControl.chevron(in: NSRect(x: bounds.maxX - 15, y: 0, width: 11, height: bounds.height), color: icon.withAlphaComponent(0.6))
            return
        }
        for (index, rect) in rects().enumerated() {
            let selected = index == selectedSegment
            if selected || (index == hovered && items[index].isEnabled) {
                (selected ? ToolbarLayout.accentColor : icon.withAlphaComponent(0.08)).setFill()
                NSBezierPath(roundedRect: rect, xRadius: BarControl.radius - 1.5, yRadius: BarControl.radius - 1.5).fill()
            }
            draw(items[index], in: rect, color: selected ? Theme.foreground(on: ToolbarLayout.accentColor) : icon.withAlphaComponent(0.75))
        }
    }

    // MARK: Events

    private func choose(_ index: Int) {
        guard isEnabled, items.indices.contains(index), items[index].isEnabled, index != selectedSegment else { return }
        selectedSegment = index
        sendAction(action, to: target)
    }

    private func index(at event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        if isCollapsed { return bounds.contains(point) ? selectedSegment : nil }
        return rects().firstIndex { $0.contains(point) }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        if isCollapsed { popUp() } else if let index = index(at: event) { choose(index) }
    }
    override func mouseDragged(with event: NSEvent) {
        guard isEnabled, !isCollapsed, let index = index(at: event) else { return }
        choose(index)
    }
    override func mouseUp(with event: NSEvent) {}

    private func popUp() {
        makeMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.maxY + 4 : -4), in: self)
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.appearance = effectiveAppearance
        for (index, item) in items.enumerated() {
            let entry = NSMenuItem(title: item.label ?? item.toolTip ?? "", action: #selector(menuChose(_:)), keyEquivalent: "")
            entry.target = self
            entry.tag = index
            entry.isEnabled = item.isEnabled
            entry.state = index == selectedSegment ? .on : .off
            if let image = item.image {
                let template = BarControl.tinted(image, .black)
                template.isTemplate = true
                entry.image = template
                entry.keepImageVisible()
            }
            menu.addItem(entry)
        }
        return menu
    }

    @objc private func menuChose(_ sender: NSMenuItem) { choose(sender.tag) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }
    override func mouseEntered(with event: NSEvent) { NSCursor.arrow.set(); hovered = index(at: event) }
    override func mouseMoved(with event: NSEvent) { NSCursor.arrow.set(); hovered = index(at: event) }
    override func mouseExited(with event: NSEvent) { hovered = nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Accessibility

    override func accessibilityChildren() -> [Any]? {
        guard !isCollapsed else { return nil }
        return zip(items, rects()).enumerated().map { index, pair in
            let element = Choice()
            element.setAccessibilityParent(self)
            element.setAccessibilityRole(.radioButton)
            element.setAccessibilityLabel(pair.0.label ?? pair.0.toolTip ?? "\(index + 1)")
            element.setAccessibilityValue(index == selectedSegment ? 1 : 0)
            element.setAccessibilityEnabled(pair.0.isEnabled && isEnabled)
            element.setAccessibilityFrameInParentSpace(pair.1)
            element.onPress = { [weak self] in self?.choose(index) }
            return element
        }
    }
    override func accessibilityPerformPress() -> Bool {
        guard isCollapsed, isEnabled else { return false }
        popUp()
        return true
    }

    private final class Choice: NSAccessibilityElement {
        var onPress: (() -> Void)?
        override func accessibilityPerformPress() -> Bool { onPress?(); return onPress != nil }
    }
}

/// A pill button: an on/off option, a one-shot command, or a value that opens a picker.
final class BarPillButton: NSButton {
    var symbol: String? { didSet { needsDisplay = true } }
    var titleFont = BarControl.font { didSet { needsDisplay = true } }
    var showsChevron = false { didSet { needsDisplay = true } }
    /// Solid background (confirm and cancel while editing text).
    var solidColor: NSColor? { didSet { needsDisplay = true } }
    /// Drawn in the title's place (Beautify's current background).
    var preview: NSImage? { didSet { needsDisplay = true } }
    /// No resting surface: rows of glyphs and emoji.
    var isQuiet = false { didSet { needsDisplay = true } }
    /// Draw the title beside the symbol instead of the symbol alone.
    var showsTitle = false { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    override var title: String { didSet { invalidateIntrinsicContentSize() } }
    override var intrinsicContentSize: NSSize { NSSize(width: naturalWidth, height: 26) }
    private var isHovered = false { didSet { if oldValue != isHovered { needsDisplay = true } } }
    private var tracking: NSTrackingArea?

    init(title: String, symbol: String? = nil, toggles: Bool = false, isOn: Bool = false,
         target: AnyObject?, action: Selector?) {
        self.symbol = symbol
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        setButtonType(toggles ? .toggle : .momentaryChange)
        state = isOn ? .on : .off
        focusRingType = .none
        self.target = target
        self.action = action
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError() }

    var naturalWidth: CGFloat {
        var width: CGFloat = 0
        if symbol != nil { width += 16 }
        if let preview { width += preview.size.width }
        if symbol != nil && showsTitle { width += 5 }
        if (symbol == nil || showsTitle) && preview == nil {
            width += ceil((title as NSString).size(withAttributes: [.font: titleFont]).width)
        }
        if showsChevron { width += title.isEmpty && symbol == nil && preview == nil ? 8 : 12 }
        return max(isQuiet ? 24 : 26, width + (isQuiet ? 6 : 16))
    }

    override func draw(_ dirtyRect: NSRect) {
        let on = state == .on
        let pressed = isHighlighted
        let shape = NSBezierPath(roundedRect: bounds, xRadius: BarControl.radius, yRadius: BarControl.radius)
        var content = on ? ToolbarLayout.accentColor : ToolbarLayout.iconColor
        if let solidColor {
            solidColor.setFill()
            shape.fill()
            if isHovered || pressed {
                NSColor.black.withAlphaComponent(pressed ? 0.2 : 0.08).setFill()
                shape.fill()
            }
            content = Theme.foreground(on: solidColor)
        } else if !isQuiet || on || isHovered || pressed {
            BarControl.fill(on: on, hovered: isHovered, pressed: pressed).setFill()
            shape.fill()
        }
        if !isEnabled { content = content.withAlphaComponent(0.3) }

        var rect = bounds
        if showsChevron {
            let bare = title.isEmpty && symbol == nil && preview == nil
            let slot = bare ? bounds : NSRect(x: bounds.maxX - 17, y: 0, width: 10, height: bounds.height)
            BarControl.chevron(in: slot, color: content.withAlphaComponent(isEnabled ? 0.65 : 0.25))
            if bare { return }
            rect.size.width -= 12
        }
        if let preview {
            let origin = NSPoint(x: (rect.midX - preview.size.width / 2).rounded(), y: (rect.midY - preview.size.height / 2).rounded())
            preview.draw(in: NSRect(origin: origin, size: preview.size), from: .zero, operation: .sourceOver,
                         fraction: isEnabled ? 1 : 0.4, respectFlipped: true, hints: nil)
        } else if let symbol, showsTitle {
            let attributes: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: content]
            let size = (title as NSString).size(withAttributes: attributes)
            let left = (rect.midX - (16 + 5 + size.width) / 2).rounded()
            Theme.symbol(symbol, size: 12.5, weight: .medium, color: content)?
                .drawCentered(in: NSRect(x: left, y: 0, width: 16, height: rect.height))
            (title as NSString).draw(at: NSPoint(x: left + 21, y: (rect.midY - size.height / 2).rounded()), withAttributes: attributes)
        } else if let symbol {
            Theme.symbol(symbol, size: 12.5, weight: .medium, color: content)?.drawCentered(in: rect)
        } else {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byTruncatingTail
            let attributes: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: content, .paragraphStyle: paragraph]
            let size = (title as NSString).size(withAttributes: attributes)
            (title as NSString).draw(in: NSRect(x: rect.minX + 2, y: (rect.midY - size.height / 2).rounded(),
                                                width: rect.width - 4, height: ceil(size.height)), withAttributes: attributes)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }
    override func mouseEntered(with event: NSEvent) { NSCursor.arrow.set(); isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A round colour well.
final class BarColorWell: NSButton {
    var color: NSColor { didSet { needsDisplay = true } }
    /// The colour applies (its option is on).
    var isActive: Bool { didSet { needsDisplay = true } }

    init(color: NSColor, isActive: Bool, tag: Int, target: AnyObject?, action: Selector) {
        self.color = color
        self.isActive = isActive
        super.init(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
        title = ""
        isBordered = false
        focusRingType = .none
        self.tag = tag
        self.target = target
        self.action = action
        setAccessibilityLabel(L("Color"))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let dot = NSBezierPath(ovalIn: bounds.insetBy(dx: 1.5, dy: 1.5))
        color.withAlphaComponent(isActive ? 1 : 0.35).setFill()
        dot.fill()
        dot.lineWidth = 1
        ToolbarLayout.iconColor.withAlphaComponent(isActive ? 0.35 : 0.18).setStroke()
        dot.stroke()
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The drawing colour: common colours one click away, then a well with the current
/// colour that opens the full picker.
final class ColorSwatchStrip: NSView {
    static let quickColors: [NSColor] = [.systemRed, .systemOrange, .systemYellow, .systemGreen, .systemBlue, .black, .white]

    /// What stays when the row is short of room; the picker has the rest.
    static let fewerQuickColors: [NSColor] = [.systemRed, .systemYellow, .systemGreen, .systemBlue]

    private let colors: [NSColor]
    var current: NSColor { didSet { needsDisplay = true } }
    var onPick: ((NSColor) -> Void)?
    var onOpenPicker: ((NSView) -> Void)?
    private var hovered: Int? { didSet { if oldValue != hovered { needsDisplay = true } } }
    private var tracking: NSTrackingArea?
    private let dot: CGFloat = 16
    private let pitch: CGFloat = 21
    private let wellWidth: CGFloat = 24

    /// `quickColors` is empty for tools that rarely use the drawing colour.
    init(current: NSColor, quickColors: [NSColor]) {
        self.current = current
        colors = quickColors
        super.init(frame: .zero)
        frame.size = NSSize(width: CGFloat(colors.count) * pitch + wellWidth, height: BarControl.height)
        toolTip = L("Color")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("Color"))
    }
    required init?(coder: NSCoder) { fatalError() }

    private func rect(_ index: Int) -> NSRect {
        if index == colors.count {
            return NSRect(x: CGFloat(colors.count) * pitch + 2, y: (bounds.height - 20) / 2, width: 20, height: 20)
        }
        return NSRect(x: CGFloat(index) * pitch + (pitch - dot) / 2, y: (bounds.height - dot) / 2, width: dot, height: dot)
    }

    private static func matches(_ lhs: NSColor, _ rhs: NSColor) -> Bool {
        guard let l = lhs.usingColorSpace(.sRGB), let r = rhs.usingColorSpace(.sRGB) else { return false }
        return abs(l.redComponent - r.redComponent) < 0.02 && abs(l.greenComponent - r.greenComponent) < 0.02
            && abs(l.blueComponent - r.blueComponent) < 0.02
    }

    override func draw(_ dirtyRect: NSRect) {
        let icon = ToolbarLayout.iconColor
        for (index, color) in colors.enumerated() {
            let selected = Self.matches(color, current)
            let circle = rect(index).insetBy(dx: selected ? 1.5 : (hovered == index ? -0.5 : 0.5), dy: selected ? 1.5 : (hovered == index ? -0.5 : 0.5))
            color.setFill()
            NSBezierPath(ovalIn: circle).fill()
            let edge = NSBezierPath(ovalIn: circle)
            edge.lineWidth = 0.75
            icon.withAlphaComponent(0.28).setStroke()
            edge.stroke()
            if selected {
                let ring = NSBezierPath(ovalIn: rect(index).insetBy(dx: -1, dy: -1))
                ring.lineWidth = 1.5
                ToolbarLayout.accentColor.setStroke()
                ring.stroke()
            }
        }
        // The well: a spectrum ring says "any colour", its centre is the current one.
        let well = rect(colors.count)
        let centre = NSPoint(x: well.midX, y: well.midY)
        for step in 0..<24 {
            let wedge = NSBezierPath()
            wedge.move(to: centre)
            // Overlap a little, or the seams show.
            wedge.appendArc(withCenter: centre, radius: well.width / 2, startAngle: CGFloat(step) * 15, endAngle: CGFloat(step) * 15 + 16)
            wedge.close()
            NSColor(hue: CGFloat(step) / 24, saturation: 0.85, brightness: 0.95, alpha: 1).setFill()
            wedge.fill()
        }
        ToolbarLayout.bgColor.withAlphaComponent(1).setFill()
        NSBezierPath(ovalIn: well.insetBy(dx: 2.5, dy: 2.5)).fill()
        current.setFill()
        NSBezierPath(ovalIn: well.insetBy(dx: hovered == colors.count ? 3.5 : 4, dy: hovered == colors.count ? 3.5 : 4)).fill()
        icon.withAlphaComponent(0.25).setStroke()
        let edge = NSBezierPath(ovalIn: well.insetBy(dx: 4, dy: 4))
        edge.lineWidth = 0.75
        edge.stroke()
    }

    private func index(at event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return nil }
        let index = Int(point.x / pitch)
        return min(max(0, index), colors.count)
    }

    private func activate(_ index: Int) {
        if index == colors.count { onOpenPicker?(self) } else { onPick?(colors[index]) }
    }

    override func mouseDown(with event: NSEvent) { if let index = index(at: event) { activate(index) } }
    override func mouseUp(with event: NSEvent) {}
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }
    override func mouseEntered(with event: NSEvent) { NSCursor.arrow.set(); hovered = index(at: event) }
    override func mouseMoved(with event: NSEvent) { NSCursor.arrow.set(); hovered = index(at: event) }
    override func mouseExited(with event: NSEvent) { hovered = nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func accessibilityChildren() -> [Any]? {
        (0...colors.count).map { index in
            let element = SwatchElement()
            element.setAccessibilityParent(self)
            element.setAccessibilityRole(.button)
            let color = index == colors.count ? current : colors[index]
            element.setAccessibilityLabel(NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor || index == colors.count
                ? "\(L("Color")) \(color.accessibilityName)" : color.accessibilityName)
            element.setAccessibilityFrameInParentSpace(rect(index))
            element.onPress = { [weak self] in self?.activate(index) }
            return element
        }
    }

    private final class SwatchElement: NSAccessibilityElement {
        var onPress: (() -> Void)?
        override func accessibilityPerformPress() -> Bool { onPress?(); return onPress != nil }
    }
}

/// The More popover: every command that is not on the bar, as labelled tiles.
final class ToolbarOverflowView: NSView {
    struct Entry {
        let action: ToolbarButtonAction
        let title: String
        let symbol: String?
        let isOn: Bool
        let hasOptions: Bool
        let isTool: Bool
        let shortcut: String?
    }

    private(set) var tiles: [PanelButton] = []
    var onSelect: ((ToolbarButtonAction) -> Void)?
    var onOptions: ((ToolbarButtonAction) -> Void)?

    init(entries: [Entry]) {
        super.init(frame: .zero)
        let inset: CGFloat = 12, gap: CGFloat = 6
        let tile = NSSize(width: 88, height: 70)
        let columns = min(4, max(1, entries.count))
        let groups = [entries.filter(\.isTool), entries.filter { !$0.isTool }].filter { !$0.isEmpty }
        var y = inset
        for (index, group) in groups.enumerated() {
            if index > 0 {
                let rule = HairlineView(frame: NSRect(x: inset, y: y + 3, width: CGFloat(columns) * (tile.width + gap) - gap, height: 1))
                addSubview(rule)
                y += 1 + 8 + 2
            }
            for (position, entry) in group.enumerated() {
                let button = PanelButton(.tile, title: entry.title, symbols: entry.symbol.map { [$0] } ?? [], detail: entry.shortcut)
                if let symbol = entry.symbol, symbol.hasPrefix("_custom.") {
                    button.customGlyph = { ToolbarButtonView.customIcon(named: symbol, pointSize: $0 - 1, color: $1) }
                }
                button.isOn = entry.isOn
                button.onPress = { [weak self] in self?.onSelect?(entry.action) }
                if entry.hasOptions { button.onOptions = { [weak self] _ in self?.onOptions?(entry.action) } }
                button.frame = NSRect(x: inset + CGFloat(position % columns) * (tile.width + gap),
                                      y: y + CGFloat(position / columns) * (tile.height + gap), width: tile.width, height: tile.height)
                addSubview(button)
                tiles.append(button)
            }
            y += CGFloat((group.count + columns - 1) / columns) * (tile.height + gap)
        }
        frame.size = NSSize(width: inset * 2 + CGFloat(columns) * (tile.width + gap) - gap, height: y - gap + inset)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
}
