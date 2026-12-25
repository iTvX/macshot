import Cocoa

/// One settings page: a fixed title and scrolling sections of grouped rows.
final class SettingsPageView: NSView {

    static let headerHeight: CGFloat = 52
    static let inset: CGFloat = 24

    private final class FlippedStackView: NSStackView {
        override var isFlipped: Bool { true }
    }

    private let stack = FlippedStackView()

    init(title: String) {
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.systemFont(ofSize: 17, weight: .semibold)
        label.lineBreakMode = .byTruncatingTail

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        // The header already clears the title bar; automatic insets would add to it.
        scroll.automaticallyAdjustsContentInsets = false

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Theme.Space.xl
        stack.edgeInsets = NSEdgeInsets(top: 4, left: Self.inset, bottom: Self.inset, right: Self.inset)
        scroll.documentView = stack

        for view in [label, scroll, stack] { view.translatesAutoresizingMaskIntoConstraints = false }
        addSubview(label)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Self.inset),
            label.centerYAnchor.constraint(equalTo: topAnchor, constant: Self.headerHeight / 2),
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: Self.headerHeight),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Slightly darker than the cards; the plain window colour is as white as they are.
    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        (isDark ? NSColor.windowBackgroundColor : NSColor(white: 0.957, alpha: 1)).setFill()
        dirtyRect.intersection(bounds).fill()
    }

    /// Appends a card, with an optional heading and note above it and a note below.
    @discardableResult
    func addSection(_ title: String? = nil, note: String? = nil, footer: String? = nil) -> SettingsCard {
        let card = SettingsCard()
        let section = NSStackView()
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = 8
        if let title {
            let heading = NSTextField(labelWithString: title)
            heading.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
            section.addArrangedSubview(heading)
            if note != nil { section.setCustomSpacing(3, after: heading) }
        }
        if let note { section.addArrangedSubview(Self.noteLabel(note)) }
        section.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
        if let footer { section.addArrangedSubview(Self.noteLabel(footer)) }
        card.section = section
        add(section)
        return card
    }

    /// Appends a full-width view of its own.
    func add(_ view: NSView) {
        stack.addArrangedSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -2 * Self.inset).isActive = true
    }

    static func noteLabel(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = Theme.Font.note
        label.textColor = .secondaryLabelColor
        label.isSelectable = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }
}

/// Rows grouped on one rounded surface, separated by hairlines.
final class SettingsCard: NSView {

    /// The card with its heading and notes; hide this to hide the group.
    weak var section: NSView?
    private let rows = NSStackView()

    init() {
        super.init(frame: .zero)
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 0
        for view in [self, rows] { view.translatesAutoresizingMaskIntoConstraints = false }
        addSubview(rows)
        NSLayoutConstraint.activate([
            rows.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            rows.leadingAnchor.constraint(equalTo: leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                 xRadius: Theme.Radius.card, yRadius: Theme.Radius.card)
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        (isDark ? NSColor.white.withAlphaComponent(0.05) : NSColor.white).setFill()
        shape.fill()
        Theme.hairline.setStroke()
        shape.stroke()
    }

    /// Title and note on the left, controls on the right.
    @discardableResult
    func addRow(_ title: String, note: String? = nil, icon: NSImage? = nil, controls: [NSView]) -> SettingsRow {
        let row = SettingsRow(title: title, note: note, icon: icon, controls: controls)
        add(row)
        return row
    }

    /// Adds a row of any kind across the card's full width.
    func add(_ row: NSView) {
        if !rows.arrangedSubviews.isEmpty {
            let line = HairlineView()
            let holder = NSView()
            for view in [line, holder] { view.translatesAutoresizingMaskIntoConstraints = false }
            holder.addSubview(line)
            rows.addArrangedSubview(holder)
            NSLayoutConstraint.activate([
                holder.widthAnchor.constraint(equalTo: rows.widthAnchor),
                holder.heightAnchor.constraint(equalToConstant: 1),
                line.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: SettingsRow.inset),
                line.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -SettingsRow.inset),
                line.topAnchor.constraint(equalTo: holder.topAnchor),
                line.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
            ])
        }
        rows.addArrangedSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
    }

    /// Rows side by side in equal columns, for many short settings.
    func addGrid(_ cells: [SettingsRow], columns: Int = 2) {
        for start in stride(from: 0, to: cells.count, by: columns) {
            var line: [NSView] = Array(cells[start..<min(start + columns, cells.count)])
            while line.count < columns { line.append(NSView()) }
            let stack = NSStackView(views: line)
            stack.orientation = .horizontal
            stack.distribution = .fillEqually
            stack.spacing = 0
            add(stack)
        }
    }

    func removeAllRows() {
        for view in rows.arrangedSubviews {
            rows.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }
}

/// One setting. Clicking anywhere on a switch's row flips it, as a checkbox title does.
final class SettingsRow: NSView {

    static let inset: CGFloat = 14
    let titleLabel: NSTextField
    private let toggle: NSSwitch?

    init(title: String, note: String? = nil, noteView: NSView? = nil, icon: NSImage? = nil, controls: [NSView], below: [NSView] = []) {
        titleLabel = NSTextField(wrappingLabelWithString: Self.plainTitle(title))
        toggle = controls.lazy.compactMap { $0 as? NSSwitch }.first
        super.init(frame: .zero)
        titleLabel.font = Theme.Font.body
        titleLabel.isSelectable = false
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let text = NSStackView(views: [titleLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        if let note { text.addArrangedSubview(SettingsPageView.noteLabel(note)) }
        if let noteView {
            noteView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            text.addArrangedSubview(noteView)
        }
        text.setHuggingPriority(.defaultLow, for: .horizontal)
        for label in text.arrangedSubviews {
            label.widthAnchor.constraint(lessThanOrEqualTo: text.widthAnchor).isActive = true
        }

        // Takes the slack, so every control ends at the right edge.
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        gap.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        var line: [NSView] = [text, gap] + controls
        if let icon {
            let view = NSImageView(image: icon)
            view.imageScaling = .scaleProportionallyDown
            view.contentTintColor = .secondaryLabelColor
            view.widthAnchor.constraint(equalToConstant: max(20, icon.size.width)).isActive = true
            line.insert(view, at: 0)
        }
        for control in controls {
            control.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            if control.contentHuggingPriority(for: .horizontal) < .defaultHigh {
                control.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            }
        }
        let main = NSStackView(views: line)
        main.orientation = .horizontal
        main.alignment = .centerY
        main.spacing = 8
        main.setCustomSpacing(0, after: text)

        let column = NSStackView(views: [main] + below)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 6
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        for view in [main] + below { view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.inset),
            column.centerYAnchor.constraint(equalTo: centerYAnchor),
            column.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 7),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
        ])
        let snug = heightAnchor.constraint(equalToConstant: 40)
        snug.priority = .defaultLow
        snug.isActive = true

        for control in controls.compactMap({ $0 as? NSControl })
        where control.accessibilityLabel()?.isEmpty ?? true && !(control is NSButton && !(control is NSPopUpButton)) {
            control.setAccessibilityLabel(titleLabel.stringValue)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Titles come from labels written for a form with colons.
    static func plainTitle(_ title: String) -> String {
        title.trimmingCharacters(in: CharacterSet(charactersIn: ":：").union(.whitespaces))
    }

    override func mouseUp(with event: NSEvent) {
        guard let toggle, toggle.isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) else {
            return super.mouseUp(with: event)
        }
        toggle.performClick(nil)
    }
}

/// Shows a shortcut and records a new one when clicked. Clear and reset appear while
/// the pointer is over it, and are always there for the keyboard and VoiceOver.
final class ShortcutRecorderView: NSView {

    let field = NSTextField(labelWithString: "")
    let recordButton = NSButton(title: "", target: nil, action: nil)
    private let clearButton = NSButton(title: "", target: nil, action: nil)
    private let resetButton = NSButton(title: "", target: nil, action: nil)

    var text: String {
        get { field.stringValue }
        set { field.stringValue = newValue; updateColors() }
    }
    var isRecording = false { didSet { updateColors(); needsDisplay = true } }
    /// macOS or another app holds this shortcut.
    var isUnavailable = false { didSet { updateColors() } }
    private var isHovered = false { didSet { updateColors(); needsDisplay = true } }
    private var tracking: NSTrackingArea?

    init(name: String, tag: Int, width: CGFloat, target: AnyObject, record: Selector, clear: Selector, reset: Selector) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        field.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        field.lineBreakMode = .byTruncatingTail
        field.setAccessibilityLabel(name)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // Draws nothing; the whole pill is its click area.
        recordButton.isTransparent = true
        recordButton.target = target
        recordButton.action = record
        recordButton.tag = tag
        recordButton.toolTip = L("Click Set to record a shortcut.")
        recordButton.setAccessibilityLabel("\(L("Set")) \(name)")
        for (button, symbol, title, action) in [(clearButton, "xmark", L("None"), clear),
                                                (resetButton, "arrow.counterclockwise", L("Reset to default"), reset)] {
            button.isBordered = false
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
            button.imagePosition = .imageOnly
            button.contentTintColor = .secondaryLabelColor
            button.target = target
            button.action = action
            button.tag = tag
            button.toolTip = title
            button.setAccessibilityLabel("\(title) \(name)")
        }
        for view in [field, recordButton, clearButton, resetButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            heightAnchor.constraint(equalToConstant: 26),
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            field.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
            recordButton.leadingAnchor.constraint(equalTo: leadingAnchor),
            recordButton.trailingAnchor.constraint(equalTo: clearButton.leadingAnchor),
            recordButton.topAnchor.constraint(equalTo: topAnchor),
            recordButton.bottomAnchor.constraint(equalTo: bottomAnchor),
            resetButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            clearButton.trailingAnchor.constraint(equalTo: resetButton.leadingAnchor),
        ])
        for button in [clearButton, resetButton] {
            button.widthAnchor.constraint(equalToConstant: 18).isActive = true
            button.heightAnchor.constraint(equalToConstant: 26).isActive = true
            button.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateColors() {
        let isEmpty = text == L("None")
        field.textColor = isUnavailable ? .systemOrange
            : (isRecording ? ToolbarLayout.accentColor : (isEmpty ? .tertiaryLabelColor : .labelColor))
        // Keep the shortcut readable: the buttons only cover a long one while hovered.
        let showsButtons = isHovered && !isRecording
        clearButton.alphaValue = showsButtons && !isEmpty ? 1 : 0
        resetButton.alphaValue = showsButtons ? 1 : 0
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75),
                                 xRadius: Theme.Radius.control, yRadius: Theme.Radius.control)
        (isRecording ? ToolbarLayout.accentColor.withAlphaComponent(0.12) : Theme.fill(hovered: isHovered)).setFill()
        shape.fill()
        guard isRecording else { return }
        shape.lineWidth = 1.5
        ToolbarLayout.accentColor.setStroke()
        shape.stroke()
    }
}

/// The page list at the left of the settings window.
final class SettingsSidebar: NSVisualEffectView, NSTableViewDataSource, NSTableViewDelegate {

    struct Item {
        let id: String
        let title: String
        let symbols: [String]
        let color: NSColor
    }

    static let width: CGFloat = 200
    private let items: [Item]
    private let table = NSTableView()
    var onSelect: ((String) -> Void)?

    init(items: [Item]) {
        self.items = items
        super.init(frame: .zero)
        material = .sidebar
        blendingMode = .behindWindow

        let column = NSTableColumn(identifier: .init("page"))
        table.addTableColumn(column)
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .sourceList
        table.rowHeight = 32
        table.allowsEmptySelection = false
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel(L("Settings"))

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = table
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: SettingsPageView.headerHeight - 6),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func select(_ id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }), table.selectedRow != index else { return }
        table.selectRowIndexes([index], byExtendingSelection: false)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = items[row]
        let cell = NSTableCellView()
        let icon = NSImageView(image: Self.badge(item))
        let label = NSTextField(labelWithString: item.title)
        label.font = Theme.Font.body
        label.lineBreakMode = .byTruncatingTail
        for view in [icon, label] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
        }
        cell.textField = label
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 22),
            icon.heightAnchor.constraint(equalToConstant: 22),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard items.indices.contains(table.selectedRow) else { return }
        onSelect?(items[table.selectedRow].id)
    }

    /// A white glyph on a coloured tile, as in System Settings.
    private static func badge(_ item: Item) -> NSImage {
        NSImage(size: NSSize(width: 22, height: 22), flipped: false) { rect in
            let tile = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 5.5, yRadius: 5.5)
            NSGradient(starting: item.color.blended(withFraction: 0.18, of: .white) ?? item.color, ending: item.color)?
                .draw(in: tile, angle: -90)
            Theme.symbol(item.symbols, size: 11.5, weight: .medium, color: .white)?.drawCentered(in: rect)
            return true
        }
    }
}
