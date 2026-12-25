import Cocoa

/// Everything the menu bar panel can do. The app delegate supplies the work; the
/// panel only decides how it is presented.
@MainActor
struct StatusPanelActions {
    var capture: (CaptureMenuItemID) -> Void = { _ in }
    var recordArea: () -> Void = {}
    var recordScreen: () -> Void = {}
    var showRecordings: () -> Void = {}
    var copyHistoryEntry: (HistoryEntry) -> Void = { _ in }
    var showHistory: () -> Void = {}
    var clearHistory: () -> Void = {}
    var openImage: () -> Void = {}
    var openVideo: () -> Void = {}
    var openFromClipboard: () -> Void = {}
    var pinFromClipboard: () -> Void = {}
    var openSettings: () -> Void = {}
    var checkForUpdates: () -> Void = {}
    var quit: () -> Void = {}
}

/// A control the arrow keys can reach.
@MainActor
protocol PanelFocusable: NSView {
    var isFocused: Bool { get set }
    func activateFromKeyboard()
}

extension PanelButton: PanelFocusable {
    func activateFromKeyboard() { press() }
}

extension PanelSegments: PanelFocusable {
    func activateFromKeyboard() { select((selectedIndex + 1) % max(1, accessibilityChildren()?.count ?? 1)) }
}

/// Contents of the menu bar panel: capture modes as a grid, recording beneath them,
/// recent captures as pictures, and the occasional commands last.
@MainActor
final class StatusPanelView: NSView {

    static let width: CGFloat = 360
    static let delayChoices = [0, 3, 5, 10, 30]
    /// The strip shows the newest captures; the history panel shows all of them.
    static let recentLimit = 12

    private let actions: StatusPanelActions
    private let entries: [HistoryEntry]
    /// Closes the panel, then runs the command once it is off screen, so it can
    /// neither appear in a capture nor cover a dialog.
    private let perform: (@escaping () -> Void) -> Void
    private(set) var focusables: [PanelFocusable] = []
    private var recentTiles: [RecentCaptureTile] = []

    private let inset: CGFloat = 14
    private let gap: CGFloat = 8

    init(actions: StatusPanelActions, entries: [HistoryEntry], perform: @escaping (@escaping () -> Void) -> Void) {
        self.actions = actions
        self.entries = entries
        self.perform = perform
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 0))
        build()
        setAccessibilityRole(.group)
        setAccessibilityLabel("macshot")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // MARK: - Building

    private var contentWidth: CGFloat { Self.width - inset * 2 }

    private func build() {
        var y = inset
        y = addCaptureSection(at: y) + 16
        y = addRecordingSection(at: y) + 16
        y = addRecentSection(at: y) + 12
        y = addOpenSection(at: y) + 8
        y = addFooter(at: y)
        frame.size.height = y + 8
    }

    private func place(_ view: NSView, _ rect: NSRect) {
        var rect = rect
        if NSApp?.userInterfaceLayoutDirection == .rightToLeft { rect.origin.x = Self.width - rect.maxX }
        view.frame = rect
        addSubview(view)
        if let focusable = view as? PanelFocusable { focusables.append(focusable) }
    }

    private func addHeader(_ title: String, at y: CGFloat, trailing: [NSView] = []) -> CGFloat {
        // Buttons without a resting surface align by their glyphs.
        var x = Self.width - inset + (trailing.last is PanelButton ? 6 : 0)
        for view in trailing.reversed() {
            let size: NSSize
            switch view {
            case let button as PanelButton: size = NSSize(width: min(button.naturalWidth, 190), height: 22)
            case let segments as PanelSegments: size = segments.naturalSize
            default: size = view.fittingSize
            }
            x -= size.width
            place(view, NSRect(x: x, y: y, width: size.width, height: size.height))
            x -= 4
        }
        let label = NSTextField(labelWithString: title)
        label.font = Theme.Font.section
        label.textColor = Theme.secondaryText
        label.lineBreakMode = .byTruncatingTail
        place(label, NSRect(x: inset - 2, y: y + 3, width: max(0, x - inset), height: 16))
        return y + 22 + 7
    }

    private func shortcut(_ slot: HotkeyManager.HotkeySlot) -> String? {
        for kind in HotkeyManager.ShortcutKind.allCases where HotkeyManager.menuKeyEquivalent(for: slot, kind: kind) != nil {
            return HotkeyManager.displayString(for: slot, kind: kind)
        }
        return nil
    }

    /// The alternative shortcut has no room on the button, so it goes in the tooltip.
    private func alternativeHint(_ slot: HotkeyManager.HotkeySlot) -> String? {
        guard HotkeyManager.menuKeyEquivalent(for: slot) != nil,
              HotkeyManager.menuKeyEquivalent(for: slot, kind: .alternative) != nil else { return nil }
        return "\(L("Alternative")): \(HotkeyManager.displayString(for: slot, kind: .alternative))"
    }

    private func button(_ shape: PanelButton.Shape, _ title: String, _ symbols: [String],
                        slot: HotkeyManager.HotkeySlot? = nil, action: @escaping () -> Void) -> PanelButton {
        let button = PanelButton(shape, title: title, symbols: symbols, detail: shape == .link ? nil : slot.flatMap(shortcut)) {
            [weak self] in self?.perform(action)
        }
        let hints = [shape == .icon ? title : nil,
                     shape == .link ? slot.flatMap(shortcut).map { "\(title)  \($0)" } : nil,
                     slot.flatMap(alternativeHint)].compactMap { $0 }
        button.toolTip = hints.isEmpty ? nil : hints.joined(separator: "\n")
        return button
    }

    private func addCaptureSection(at top: CGFloat) -> CGFloat {
        let current = UserDefaults.standard.integer(forKey: "captureDelaySeconds")
        let segments = PanelSegments(
            labels: Self.delayChoices.map { $0 == 0 ? L("None") : "\($0)" },
            accessibilityLabels: Self.delayChoices.map { $0 == 0 ? L("None") : String(format: L("%d seconds"), $0) },
            selectedIndex: Self.delayChoices.firstIndex(of: current) ?? 0)
        segments.setAccessibilityLabel(L("Capture Delay"))
        segments.toolTip = L("Capture Delay")
        segments.onChange = { UserDefaults.standard.set(Self.delayChoices[$0], forKey: "captureDelaySeconds") }
        let timer = NSImageView(image: NSImage(systemSymbolName: "timer", accessibilityDescription: nil) ?? NSImage())
        timer.contentTintColor = Theme.secondaryText
        timer.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        timer.setFrameSize(NSSize(width: 16, height: 22))
        timer.toolTip = L("Capture Delay")

        var y = addHeader(L("Capture"), at: top, trailing: [segments])
        // Beside the segments rather than in the header list: it has no control size.
        place(timer, NSRect(x: Self.width - inset - segments.naturalSize.width - 20, y: top, width: 16, height: 22))

        let columns = 3
        let tileWidth = ((contentWidth - gap * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down)
        let tileHeight: CGFloat = 80
        for (index, item) in CaptureMenuItemID.orderedItems().enumerated() {
            let tile = button(.tile, item.title, item.symbolNames, slot: item.hotkeySlot) { [actions] in actions.capture(item) }
            tile.isPrimary = index == 0
            place(tile, NSRect(x: inset + CGFloat(index % columns) * (tileWidth + gap),
                               y: y + CGFloat(index / columns) * (tileHeight + gap),
                               width: tileWidth, height: tileHeight))
        }
        let rows = CGFloat((CaptureMenuItemID.allCases.count + columns - 1) / columns)
        y += rows * tileHeight + (rows - 1) * gap
        return y
    }

    private func addRecordingSection(at top: CGFloat) -> CGFloat {
        let folder = button(.link, L("Show Recordings in Finder"), [], action: actions.showRecordings)
        let y = addHeader(L("Recording"), at: top, trailing: [folder])
        let area = button(.row, L("Record Area"), ["rectangle.dashed.badge.record"], slot: .recordArea, action: actions.recordArea)
        let screen = button(.row, L("Record Screen"), ["menubar.dock.rectangle.badge.record"], slot: .recordScreen, action: actions.recordScreen)
        let rows = [area, screen]
        let half = ((contentWidth - gap) / 2).rounded(.down)
        // Side by side when the titles fit, else one per line.
        let stacks = rows.contains { row in
            guard row.naturalWidth > half, let detail = row.detail else { return row.naturalWidth > half }
            return row.naturalWidth - ceil((detail as NSString).size(withAttributes: [.font: Theme.Font.shortcut]).width) - 8 > half
        }
        for (index, row) in rows.enumerated() {
            row.glyphColor = Theme.recording
            if !stacks, row.naturalWidth > half, let detail = row.detail {
                row.detail = nil
                row.toolTip = [detail, row.toolTip].compactMap { $0 }.joined(separator: "\n")
            }
            place(row, stacks
                ? NSRect(x: inset, y: y + CGFloat(index) * (36 + 6), width: contentWidth, height: 36)
                : NSRect(x: inset + CGFloat(index) * (half + gap), y: y, width: half, height: 38))
        }
        return y + (stacks ? 36 * 2 + 6 : 38)
    }

    private func addRecentSection(at top: CGFloat) -> CGFloat {
        let clear = button(.icon, L("Clear History"), ["trash"], action: actions.clearHistory)
        clear.isEnabled = !entries.isEmpty
        let all = button(.link, L("Show History Panel"), [], slot: .historyOverlay, action: actions.showHistory)
        let y = addHeader(L("Recent Captures"), at: top, trailing: [clear, all])

        let height: CGFloat = 58
        guard !entries.isEmpty else {
            let empty = EmptyRecentView(text: L("No recent captures"))
            place(empty, NSRect(x: inset, y: y, width: contentWidth, height: height))
            return y + height
        }
        let tileSize = NSSize(width: 84, height: height)
        let strip = NSView(frame: .zero)
        for (index, entry) in entries.prefix(Self.recentLimit).enumerated() {
            let tile = RecentCaptureTile(entry: entry) { [weak self, actions] in
                self?.perform { actions.copyHistoryEntry(entry) }
            }
            tile.frame = NSRect(origin: NSPoint(x: CGFloat(index) * (tileSize.width + gap), y: 0), size: tileSize)
            strip.addSubview(tile)
            recentTiles.append(tile)
            focusables.append(tile)
        }
        strip.frame.size = NSSize(width: CGFloat(recentTiles.count) * (tileSize.width + gap) - gap, height: height)
        let scroll = HorizontalWheelScrollView()
        scroll.drawsBackground = false
        scroll.horizontalScrollElasticity = .allowed
        scroll.verticalScrollElasticity = .none
        scroll.documentView = strip
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = Theme.Radius.card
        scroll.layer?.masksToBounds = true
        // Runs to the panel's trailing edge, which shows that there is more to scroll to.
        let overflows = strip.frame.width > contentWidth
        place(scroll, NSRect(x: inset, y: y, width: contentWidth + (overflows ? inset : 0), height: height))
        // The visible ones now; the rest after the panel is on screen.
        recentTiles.prefix(4).forEach { $0.loadThumbnail() }
        let rest = Array(recentTiles.dropFirst(4))
        if !rest.isEmpty { DispatchQueue.main.async { rest.forEach { $0.loadThumbnail() } } }
        return y + height
    }

    private func addOpenSection(at top: CGFloat) -> CGFloat {
        let rule = HairlineView()
        place(rule, NSRect(x: inset, y: top, width: contentWidth, height: 1))
        let links = [
            button(.link, L("Open Image..."), ["photo"], action: actions.openImage),
            button(.link, L("Open from Clipboard"), ["doc.on.clipboard"], slot: .openFromClipboard, action: actions.openFromClipboard),
            button(.link, L("Open Video..."), ["film"], action: actions.openVideo),
            button(.link, L("Pin from Clipboard"), ["pin"], slot: .pinFromClipboard, action: actions.pinFromClipboard),
        ]
        // Links align with the content edge by their glyphs, not by their hover shape.
        let origin = inset - 8
        let width = ((Self.width - origin * 2 - 4) / 2).rounded(.down)
        let y = top + 1 + 7
        let columns = links.contains { $0.naturalWidth > width } ? 1 : 2
        for (index, link) in links.enumerated() {
            place(link, NSRect(x: origin + CGFloat(index % columns) * (width + 4), y: y + CGFloat(index / columns) * 28,
                               width: columns == 1 ? Self.width - origin * 2 : width, height: 28))
        }
        return y + CGFloat(links.count / columns) * 28
    }

    private func addFooter(at top: CGFloat) -> CGFloat {
        let rule = HairlineView()
        place(rule, NSRect(x: inset, y: top, width: contentWidth, height: 1))
        let settings = button(.link, L("Settings..."), ["gearshape"], action: actions.openSettings)
        let updates = button(.link, L("Check for Updates..."), ["arrow.triangle.2.circlepath"], action: actions.checkForUpdates)
        let quit = button(.link, L("Quit macshot"), ["power"], action: actions.quit)
        settings.toolTip = "\(L("Settings..."))  ⌘,"
        quit.toolTip = "\(L("Quit macshot"))  ⌘Q"
        let origin = inset - 8
        let available = Self.width - origin * 2
        let y = top + 1 + 7
        // Long translations: Quit, then the update check, fall back to their glyphs.
        for link in [quit, updates] where width(of: [settings, updates, quit]) > available { link.showsTitle = false }
        let widths = [settings, updates, quit].map { width(of: [$0]) }
        place(settings, NSRect(x: origin, y: y, width: widths[0], height: 28))
        place(updates, NSRect(x: origin + widths[0] + ((available - widths.reduce(0, +)) / 2).rounded(), y: y, width: widths[1], height: 28))
        place(quit, NSRect(x: Self.width - origin - widths[2], y: y, width: widths[2], height: 28))
        if !updates.showsTitle { updates.toolTip = L("Check for Updates...") }
        return y + 28
    }

    private func width(of links: [PanelButton]) -> CGFloat {
        links.reduce(0) { $0 + ($1.showsTitle ? $1.naturalWidth : 32) }
    }

    // MARK: - Keyboard

    private var focusedIndex: Int? { focusables.firstIndex { $0.isFocused } }

    private func focus(_ index: Int) {
        for (i, control) in focusables.enumerated() { control.isFocused = i == index }
        let control = focusables[index]
        control.scrollToVisible(control.bounds.insetBy(dx: -8, dy: 0))
        NSAccessibility.post(element: control, notification: .focusedUIElementChanged)
    }

    private enum Direction { case left, right, up, down }

    private func moveFocus(_ direction: Direction) {
        guard let current = focusedIndex else { focus(0); return }
        if let segments = focusables[current] as? PanelSegments, direction == .left || direction == .right {
            segments.select(segments.selectedIndex + (direction == .right ? 1 : -1))
            return
        }
        let from = convert(focusables[current].bounds, from: focusables[current])
        // Nearest control that way, preferring ones in line with the current control.
        var best: (index: Int, score: CGFloat)?
        for (index, control) in focusables.enumerated() where index != current {
            if let button = control as? PanelButton, !button.isEnabled { continue }
            let to = convert(control.bounds, from: control)
            let along: CGFloat, across: CGFloat
            switch direction {
            case .left: along = from.midX - to.midX; across = abs(from.midY - to.midY)
            case .right: along = to.midX - from.midX; across = abs(from.midY - to.midY)
            case .up: along = from.midY - to.midY; across = abs(from.midX - to.midX)
            case .down: along = to.midY - from.midY; across = abs(from.midX - to.midX)
            }
            guard along > 6 else { continue }
            if (direction == .left || direction == .right) && across > 20 { continue }
            let score = along + across * 1.5
            if best == nil || score < best!.score { best = (index, score) }
        }
        if let best { focus(best.index) }
    }

    /// Returns false for keys the panel does not use.
    func handleKey(_ event: NSEvent) -> Bool {
        if KeyboardShortcutMatcher.matches(event, character: ",", modifiers: .command) { perform(actions.openSettings); return true }
        if KeyboardShortcutMatcher.matches(event, character: "q", modifiers: .command) { perform(actions.quit); return true }
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch event.keyCode {
        case 123: moveFocus(.left)
        case 124: moveFocus(.right)
        case 125: moveFocus(.down)
        case 126: moveFocus(.up)
        case 48:
            let step = event.modifierFlags.contains(.shift) ? -1 : 1
            let count = focusables.count
            focus(((focusedIndex ?? (step > 0 ? -1 : 0)) + step + count) % count)
        case 36, 76, 49:
            guard let focusedIndex else { return false }
            focusables[focusedIndex].activateFromKeyboard()
        default: return false
        }
        return true
    }
}

// MARK: - Pieces

/// One capture in the recent strip. Clicking copies it again.
@MainActor
final class RecentCaptureTile: NSView, PanelFocusable {
    private let entry: HistoryEntry
    private let onPress: () -> Void
    private var image: NSImage?
    private var isHovered = false { didSet { needsDisplay = true } }
    var isFocused = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    init(entry: HistoryEntry, onPress: @escaping () -> Void) {
        self.entry = entry
        self.onPress = onPress
        super.init(frame: .zero)
        toolTip = "\(L("Copy"))\n\(summary)"
    }
    required init?(coder: NSCoder) { fatalError() }

    private var summary: String { "\(entry.pixelWidth) \u{00D7} \(entry.pixelHeight)  —  \(entry.timeAgoString)" }

    func loadThumbnail() {
        image = ScreenshotHistory.shared.loadThumbnail(for: entry)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.card - 2, yRadius: Theme.Radius.card - 2)
        Theme.fill().setFill()
        shape.fill()
        if let image, image.size.width > 0, image.size.height > 0 {
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            // Fill the tile; long pages show their top.
            let scale = max(bounds.width / image.size.width, bounds.height / image.size.height)
            let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: NSRect(x: (bounds.width - size.width) / 2, y: bounds.height - size.height,
                                  width: size.width, height: size.height),
                       from: .zero, operation: .sourceOver, fraction: 1)
            if isHovered {
                NSColor.black.withAlphaComponent(0.42).setFill()
                bounds.fill()
                Theme.symbol("doc.on.doc", size: 15, weight: .medium, color: .white)?.drawCentered(in: bounds)
            }
            NSGraphicsContext.restoreGraphicsState()
        } else {
            Theme.symbol("photo", size: 15, color: .tertiaryLabelColor)?.drawCentered(in: bounds)
        }
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: isFocused ? 1 : 0.25, dy: isFocused ? 1 : 0.25),
                                xRadius: Theme.Radius.card - 2, yRadius: Theme.Radius.card - 2)
        edge.lineWidth = isFocused ? 2 : 0.5
        (isFocused ? Theme.accent : NSColor.labelColor.withAlphaComponent(0.18)).setStroke()
        edge.stroke()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress() }
    }
    func activateFromKeyboard() { onPress() }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { "\(L("Copy")), \(summary)" }
    override func accessibilityPerformPress() -> Bool { onPress(); return true }
}

/// Placeholder where recent captures will appear.
private final class EmptyRecentView: NSView {
    private let text: String
    init(text: String) { self.text = text; super.init(frame: .zero); setAccessibilityElement(true); setAccessibilityRole(.staticText); setAccessibilityLabel(text) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Theme.Radius.card, yRadius: Theme.Radius.card)
        outline.setLineDash([4, 3], count: 2, phase: 0)
        NSColor.labelColor.withAlphaComponent(0.16).setStroke()
        outline.stroke()
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.Font.note, .foregroundColor: Theme.secondaryText]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: NSPoint(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded()), withAttributes: attributes)
    }
}

final class HairlineView: NSView {
    override func draw(_ dirtyRect: NSRect) { Theme.hairline.setFill(); bounds.fill() }
}

/// A plain mouse wheel scrolls sideways too; trackpads keep their direction.
private final class HorizontalWheelScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        guard !event.hasPreciseScrollingDeltas, event.scrollingDeltaX == 0, let document = documentView else {
            super.scrollWheel(with: event); return
        }
        let limit = max(0, document.frame.width - contentView.bounds.width)
        let x = max(0, min(limit, contentView.bounds.minX - event.scrollingDeltaY * 12))
        contentView.scroll(to: NSPoint(x: x, y: 0))
        reflectScrolledClipView(contentView)
    }
}
