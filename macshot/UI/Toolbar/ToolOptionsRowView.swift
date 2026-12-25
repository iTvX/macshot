import Cocoa

/// The options row attached to the bar: drawing colour, the current tool's options, and
/// undo/redo at its end. The row is as wide as the bar. When a tool has more options
/// than fit, choices collapse into pop-ups first; whole groups then wrap onto further
/// lines instead of scrolling.
class ToolOptionsRowView: ToolbarSurfaceView {

    /// Controls that stay together on one line.
    private struct Group {
        var controls: [(view: NSView, gap: CGFloat)] = []
        /// Hairline before the group; nil where a small gap is enough.
        var divider: NSView?
        var width: CGFloat {
            controls.enumerated().reduce(0) { $0 + $1.element.view.frame.width + ($1.offset > 0 ? $1.element.gap : 0) }
        }
        /// Space before the group when it does not start a line.
        var leading: CGFloat = 13
    }

    private var groups: [Group] = []
    private var trailing = Group()
    private var maximumWidth: CGFloat = .greatestFiniteMagnitude
    /// Choices are shown as pop-ups because the row is too narrow for segments.
    private(set) var isCompact = false
    private var quickColors = ColorSwatchStrip.quickColors
    /// Dimmed together while Smart Marker sizes the stroke itself.
    private var strokeControls: [NSView] = []
    private weak var colorStrip: ColorSwatchStrip?
    private weak var collapseButton: ToolbarButtonView?

    weak var overlayView: OverlayView?
    private(set) var currentTool: AnnotationTool?
    /// When set, the options row edits this annotation's properties instead of global tool state.
    private(set) var editingAnnotation: Annotation?
    /// Snapshot taken before the first property edit, for undo.
    private var editingSnapshot: Annotation?
    static let rowHeight: CGFloat = 38
    private var rowHeight: CGFloat { Self.rowHeight }
    private let padding: CGFloat = 10
    /// Width that fits everything on one line.
    private(set) var contentWidth: CGFloat = 200
    /// Lines the controls currently wrap onto.
    private(set) var lineCount = 1

    // Consume clicks on gaps between controls so they don't fall through to OverlayView.
    // In editor mode, let gap clicks pass through so drawing works over the options area.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if let result = super.hitTest(point), result !== self { return result }
        if overlayView?.isEditorMode == true { return nil }
        return self
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        castsShadow = false  // the bar's shadow surrounds both
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A hairline where the row meets the bar.
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard joinedEdge != .none else { return }
        ToolbarLayout.iconColor.withAlphaComponent(0.1).setFill()
        NSRect(x: 0, y: joinedEdge == .top ? bounds.maxY - 1 : 0, width: bounds.width, height: 1).fill()
    }

    override func join(_ edge: JoinedEdge, extent: CGFloat = 0) {
        super.join(edge, extent: extent)
        updateCollapseGlyph()
    }

    /// The row takes this width; see `isCompact` for what happens when that is too narrow.
    func setMaximumWidth(_ width: CGFloat) {
        guard abs(width - maximumWidth) > 0.5 else { return }
        maximumWidth = width
        if let currentTool { rebuild(for: currentTool) }
    }

    // MARK: - Layout

    /// Lay the built controls out on as few lines as `maximumWidth` allows.
    private func layoutLines() {
        let filled = groups.filter { !$0.controls.isEmpty }
        contentWidth = padding * 2 + filled.enumerated().reduce(0) { $0 + $1.element.width + ($1.offset > 0 ? $1.element.leading : 0) }
            + (trailing.controls.isEmpty ? 0 : trailing.width + 13)
        let width = maximumWidth < .greatestFiniteMagnitude ? maximumWidth : contentWidth
        let available = max(120, width - padding * 2)
        // Undo and redo end the first line, or take a line of their own in a very narrow row.
        let trailingWidth = trailing.controls.isEmpty ? 0 : trailing.width + 13
        let sharesFirstLine = (filled.first?.width ?? 0) + trailingWidth <= available

        var lines: [[Int]] = [[]]
        var used: CGFloat = 0
        for (index, group) in filled.enumerated() {
            let capacity = lines.count == 1 && sharesFirstLine ? available - trailingWidth : available
            let isFirst = lines[lines.count - 1].isEmpty
            let needed = isFirst ? group.width : used + group.leading + group.width
            if needed > capacity + 0.5 && !isFirst {
                lines.append([index])
                used = group.width
            } else {
                lines[lines.count - 1].append(index)
                used = needed
            }
        }
        if !sharesFirstLine { lines.append([]) }
        lineCount = lines.count

        func placeGroup(_ group: Group, at start: CGFloat, lineY: CGFloat) -> CGFloat {
            var x = start
            for (position, control) in group.controls.enumerated() {
                if position > 0 { x += control.gap }
                let size = control.view.frame.size
                control.view.frame.origin = NSPoint(x: x, y: lineY + ((rowHeight - size.height) / 2).rounded())
                x += size.width
            }
            return x
        }
        for (lineIndex, line) in lines.enumerated() {
            let lineY = CGFloat(lines.count - 1 - lineIndex) * rowHeight
            var x = padding
            for (position, index) in line.enumerated() {
                let group = filled[index]
                group.divider?.isHidden = position == 0
                if position > 0 {
                    group.divider?.frame = NSRect(x: x + 6, y: lineY + 11, width: 1, height: rowHeight - 22)
                    x += group.leading
                }
                x = placeGroup(group, at: x, lineY: lineY)
            }
        }
        let trailingLine: CGFloat = sharesFirstLine ? CGFloat(lines.count - 1) : 0
        _ = placeGroup(trailing, at: width - padding - trailing.width, lineY: trailingLine * rowHeight)
        frame.size = NSSize(width: width, height: rowHeight * CGFloat(lineCount))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if let tool = currentTool { rebuild(for: tool) }
    }

    /// Rebuild the options row for a selected annotation's tool, reading values from the annotation.
    func rebuild(forAnnotation ann: Annotation) {
        editingAnnotation = ann
        editingSnapshot = nil  // snapshot taken on first edit
        rebuild(for: ann.tool)
    }

    /// Update colours in place without rebuilding the row (which would take a popover's anchor away).
    func updateSwatchColors() {
        guard let ov = overlayView else { return }
        colorStrip?.current = ov.currentColor
        func set(_ tag: Int, _ color: NSColor) { (viewWithTag(tag) as? BarColorWell)?.color = color }
        set(975, ov.textEditor.bgColor)
        set(976, currentTool == .loupe ? loupeOutlineColor(ov) : ov.textEditor.outlineColor)
        set(977, ov.textEditor.glyphStrokeColor)
        set(978, editingAnnotation?.outlineColor ?? Self.savedOutlineColor)
        if currentTool == .loupe, ov.currentLoupeOutlineEnabled {
            (viewWithTag(976) as? BarColorWell)?.isActive = true
            (viewWithTag(986) as? BarPillButton)?.state = .on
        }
    }

    /// Clear editing state so future rebuilds use global tool defaults.
    func clearEditingAnnotation() {
        commitEditingSnapshot()
        editingAnnotation = nil
        editingSnapshot = nil
    }

    /// Push the undo entry if we have a snapshot (i.e., at least one property was changed).
    private func commitEditingSnapshot() {
        guard let ann = editingAnnotation, let snapshot = editingSnapshot else { return }
        overlayView?.pushPropertyChangeUndo(annotation: ann, snapshot: snapshot)
        editingSnapshot = nil
    }

    /// Take a snapshot before the first edit so we can undo.
    private func ensureSnapshot() {
        guard let ann = editingAnnotation, editingSnapshot == nil else { return }
        editingSnapshot = ann.clone()
    }

    /// Rebuild the options row for the given tool. Call when tool or state changes.
    func rebuild(for tool: AnnotationTool) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            // Shorten the labels first, then the colours. A row that wraps even so has room
            // for all of them again.
            let all = ColorSwatchStrip.quickColors
            for (compact, colors) in [(false, all), (true, all), (true, ColorSwatchStrip.fewerQuickColors), (true, all)] {
                isCompact = compact
                quickColors = colors
                rebuildContent(for: tool)
                layoutLines()
                if contentWidth <= maximumWidth { break }
            }
        }
        needsDisplay = true
    }

    /// Tools drawn in the current colour show the common colours; the others only its well.
    private static let colorTools: Set<AnnotationTool> = [
        .pencil, .line, .arrow, .rectangle, .filledRectangle, .ellipse, .marker, .text, .number, .measure, .select, .colorSampler,
    ]

    private func rebuildContent(for tool: AnnotationTool) {
        subviews.forEach { $0.removeFromSuperview() }
        groups = []
        trailing = Group()
        strokeControls = []
        guard let ov = overlayView else { return }
        currentTool = tool
        defer { addTrailingControls(ov) }

        // Beautify takes the row over while it is being set up.
        if ov.showBeautifyInOptionsRow {
            addBeautifyOptions(ov)
            return
        }

        beginGroup()
        let strip = ColorSwatchStrip(current: ov.currentColor, quickColors: Self.colorTools.contains(tool) ? quickColors : [])
        strip.onPick = { [weak self, weak ov] color in
            ov?.pickDrawColor(color)
            self?.updateSwatchColors()
        }
        strip.onOpenPicker = { [weak ov] anchor in
            if PopoverHelper.toggleClosedIfOpen() { return }
            ov?.showColorPickerPopover(target: .drawColor, anchorView: anchor)
        }
        add(strip)
        colorStrip = strip

        if [.pencil, .line, .arrow, .rectangle, .ellipse, .marker, .number, .loupe].contains(tool) {
            addStrokeSlider(tool, ov)
        }
        switch tool {
        case .loupe:
            addLoupeMagnificationSlider(ov)
            addLoupeOutlineControls(ov)
        case .highlight:
            addHighlightDimSlider(ov)
            addHighlightBorderSegment(ov)
        case .pencil:
            addLineStyleSegment(ov)
            addPencilOptions(ov)
        case .line:
            addLineStyleSegment(ov)
            addOutlineControls(ov)
        case .arrow:
            addLineStyleSegment(ov)
            addArrowStyleSegment(ov)
            addOutlineControls(ov)
            addArrowFlip(ov)
        case .rectangle:
            addLineStyleSegment(ov)
            addShapeFillSegment(tool, ov)
            addCornerRadiusSlider(ov)
            addOutlineControls(ov)
        case .ellipse:
            addLineStyleSegment(ov)
            addShapeFillSegment(tool, ov)
            addOutlineControls(ov)
        case .marker:
            addSmartMarkerToggle(ov)
        case .number:
            addNumberOptions(ov)
            addOutlineControls(ov)
        case .text: addTextOptions(ov)
        case .measure: addMeasureOptions(ov)
        case .stamp: addStampOptions(ov)
        case .pixelate: addRedactOptions(ov)
        default: break
        }
    }

    // MARK: - Building blocks

    private func beginGroup(divider: Bool = true, gap: CGFloat = 8) {
        var group = Group(leading: divider ? 13 : gap)
        if divider && !groups.isEmpty {
            let line = NSView(frame: .zero)
            line.wantsLayer = true
            line.layer?.backgroundColor = ToolbarLayout.iconColor.withAlphaComponent(0.1).cgColor
            addSubview(line)
            group.divider = line
        }
        groups.append(group)
    }

    private func add(_ view: NSView, gap: CGFloat = 4) {
        addSubview(view)
        groups[groups.count - 1].controls.append((view, gap))
    }

    private func addTrailing(_ view: NSView, gap: CGFloat = 2) {
        addSubview(view)
        trailing.controls.append((view, gap))
    }

    @discardableResult
    private func addLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = BarControl.font
        label.textColor = ToolbarLayout.iconColor.withAlphaComponent(0.55)
        label.sizeToFit()
        add(label, gap: 6)
        return label
    }

    /// Stands in for a label when the row is short of space.
    @discardableResult
    private func addGlyphLabel(_ symbol: String, _ meaning: String) -> NSView {
        let view = NSImageView(image: Theme.symbol(symbol, size: 12, weight: .medium,
                                                   color: ToolbarLayout.iconColor.withAlphaComponent(0.55)) ?? NSImage())
        view.toolTip = meaning
        view.setAccessibilityElement(false)
        view.frame.size = NSSize(width: 15, height: 16)
        add(view, gap: 6)
        return view
    }

    @discardableResult
    private func addValue(_ text: String, width: CGFloat, tag: Int) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        label.textColor = ToolbarLayout.iconColor.withAlphaComponent(0.8)
        label.alignment = .left
        label.frame.size = NSSize(width: width, height: 14)
        label.tag = tag
        add(label, gap: 6)
        return label
    }

    @discardableResult
    private func addSlider(_ value: CGFloat, _ range: ClosedRange<Double>, width: CGFloat, action: Selector) -> NSSlider {
        let slider = NSSlider(value: Double(value), minValue: range.lowerBound, maxValue: range.upperBound, target: self, action: action)
        slider.controlSize = .small
        slider.isContinuous = true
        slider.trackFillColor = ToolbarLayout.accentColor
        slider.frame.size = NSSize(width: isCompact ? (width * 0.7).rounded() : width, height: 20)
        add(slider, gap: 6)
        return slider
    }

    @discardableResult
    private func addSegments(_ items: [BarSegments.Item], selected: Int, action: Selector, collapses: Bool = false) -> BarSegments {
        let segments = BarSegments(items, selected: selected, target: self, action: action)
        segments.isCollapsed = collapses && isCompact
        segments.frame.size = segments.intrinsicContentSize
        add(segments)
        return segments
    }

    @discardableResult
    private func addPill(_ title: String, symbol: String? = nil, toggles: Bool = false, isOn: Bool = false, chevron: Bool = false,
                         quiet: Bool = false, tag: Int = 0, toolTip: String? = nil, gap: CGFloat = 4, action: Selector) -> BarPillButton {
        let button = BarPillButton(title: title, symbol: symbol, toggles: toggles, isOn: isOn, target: self, action: action)
        button.showsChevron = chevron
        button.isQuiet = quiet
        button.tag = tag
        button.toolTip = toolTip
        button.frame.size = NSSize(width: button.naturalWidth, height: BarControl.height)
        add(button, gap: gap)
        return button
    }

    private func addWell(_ color: NSColor, isActive: Bool, tag: Int, action: Selector) {
        add(BarColorWell(color: color, isActive: isActive, tag: tag, target: self, action: action), gap: 5)
    }

    private func addToggle(_ title: String, symbol: String? = nil, isOn: Bool, action: @escaping (Bool) -> Void) {
        let button = addPill(title, symbol: symbol, toggles: true, isOn: isOn, toolTip: symbol == nil ? nil : title, action: #selector(ToggleHandler.toggled(_:)))
        let handler = ToggleHandler(action: action)
        button.target = handler
        objc_setAssociatedObject(button, "handler", handler, .OBJC_ASSOCIATION_RETAIN)
    }

    /// Undo, redo and the button that hides the row; ✕ and ✓ while text is being edited.
    private func addTrailingControls(_ ov: OverlayView) {
        if ov.textEditor.isEditing && currentTool == .text && !ov.showBeautifyInOptionsRow {
            for (symbol, label, color, action, tag) in [
                ("xmark", L("Cancel"), NSColor.systemRed, #selector(textCancelClicked), 990),
                ("checkmark", L("Done"), NSColor.systemGreen, #selector(textConfirmClicked), 991),
            ] {
                let button = BarPillButton(title: label, symbol: symbol, target: self, action: action)
                button.solidColor = color
                button.toolTip = label
                button.tag = tag
                button.frame.size = NSSize(width: 30, height: BarControl.height)
                addTrailing(button, gap: 4)
            }
        }
        var items = ToolbarLayout.historyButtons()
        items.append(ToolbarButton(action: .toolOptions, sfSymbol: "chevron.up", tooltip: L("Tool Options")))
        for (index, data) in items.enumerated() {
            let button = ToolbarButtonView(action: data.action, sfSymbol: data.sfSymbol, tooltip: data.tooltip)
            button.glyphSize = index == items.count - 1 ? 11 : 14
            button.frame.size = NSSize(width: index == items.count - 1 ? 24 : 28, height: 28)
            button.onClick = { [weak ov] in ov?.handleToolbarAction($0) }
            button.onHover = { [weak ov, weak button] action, hovered in
                ov?.handleToolbarButtonHover(action, hovered: hovered, button: button)
            }
            addTrailing(button, gap: index == 0 ? 8 : 1)
            if index == items.count - 1 { collapseButton = button }
        }
        updateCollapseGlyph()
    }

    private func updateCollapseGlyph() {
        guard let collapseButton else { return }
        // Points at the bar, where the row goes.
        collapseButton.sfSymbol = joinedEdge == .bottom ? "chevron.down" : "chevron.up"
        collapseButton.needsDisplay = true
    }

    // MARK: - Section builders

    private func addStrokeSlider(_ tool: AnnotationTool, _ ov: OverlayView) {
        beginGroup()
        let isLoupe = tool == .loupe
        strokeControls.append(isCompact
            ? addGlyphLabel(isLoupe ? "circle.dashed" : "lineweight", isLoupe ? L("Size") : L("Stroke"))
            : addLabel(isLoupe ? L("Size") : L("Stroke")))
        let value: CGFloat
        if isLoupe, let ann = editingAnnotation {
            value = min(ann.boundingRect.width, ann.boundingRect.height)
        } else {
            value = editingAnnotation?.strokeWidth ?? ov.activeStrokeWidthForTool(tool)
        }
        let slider = addSlider(value, isLoupe ? 40...320 : 1...30, width: 92, action: #selector(strokeSliderChanged(_:)))
        slider.tag = tool.rawValue
        slider.setAccessibilityLabel(isLoupe ? L("Size") : L("Stroke"))
        slider.toolTip = isLoupe ? L("Size") : L("Stroke")
        strokeControls.append(slider)
        strokeControls.append(addValue(isLoupe ? "\(Int(value))" : "\(Int(value))px", width: 27, tag: 997))
    }

    private func addLoupeMagnificationSlider(_ ov: OverlayView) {
        beginGroup()
        addLabel(L("Zoom"))
        let value = editingAnnotation?.loupeMagnification ?? ov.currentLoupeMagnification
        addSlider(value, 1.1...6, width: 84, action: #selector(loupeMagnificationChanged(_:))).setAccessibilityLabel(L("Zoom"))
        addValue(String(format: "%.1fx", value), width: 32, tag: 994)
    }

    private func addHighlightDimSlider(_ ov: OverlayView) {
        beginGroup()
        addLabel(L("Dim"))
        let stored = UserDefaults.standard.object(forKey: HighlightToolHandler.dimOpacityKey) as? Double
        let value = editingAnnotation?.dimOpacity ?? CGFloat(stored ?? 0.55)
        addSlider(value, 0.1...0.95, width: 92, action: #selector(highlightDimChanged(_:))).setAccessibilityLabel(L("Dim"))
        addValue("\(Int((value * 100).rounded()))%", width: 34, tag: 993)
    }

    /// Solid | Dashed border-style toggle for the highlight rect.
    private func addHighlightBorderSegment(_ ov: OverlayView) {
        beginGroup()
        let dashed: Bool
        if let ann = editingAnnotation, ann.tool == .highlight {
            dashed = ann.lineStyle == .dashed
        } else {
            dashed = UserDefaults.standard.object(forKey: HighlightToolHandler.dashedBorderKey) as? Bool ?? true
        }
        addSegments([.init(image: Self.lineStyleImage(.solid)), .init(image: Self.lineStyleImage(.dashed))],
                    selected: dashed ? 1 : 0, action: #selector(highlightBorderChanged(_:))).tag = 992
    }

    private func addLineStyleSegment(_ ov: OverlayView) {
        beginGroup()
        let isShapeTool = [AnnotationTool.rectangle, .ellipse].contains(editingAnnotation?.tool ?? ov.currentTool)
        let hasOutline = editingAnnotation?.outlineColor != nil
            || (isShapeTool && UserDefaults.standard.bool(forKey: "annotationOutlineEnabled"))
        // Outlined shapes are always solid.
        let solidOnly = isShapeTool && hasOutline
        var style = editingAnnotation?.lineStyle ?? ov.currentLineStyle
        if solidOnly && style != .solid {
            style = .solid
            if let ann = editingAnnotation {
                ann.lineStyle = .solid
                ov.cachedCompositedImage = nil
            } else {
                ov.currentLineStyle = .solid
            }
        }
        let items = LineStyle.allCases.map { BarSegments.Item(image: Self.lineStyleImage($0), isEnabled: !solidOnly || $0 == .solid) }
        addSegments(items, selected: style.rawValue, action: #selector(lineStyleChanged(_:)), collapses: true).tag = 979
    }

    private func addArrowStyleSegment(_ ov: OverlayView) {
        beginGroup(divider: !isCompact)
        addSegments(ArrowStyle.allCases.map { .init(image: Self.arrowStyleImage($0)) },
                    selected: (editingAnnotation?.arrowStyle ?? ov.currentArrowStyle).rawValue,
                    action: #selector(arrowStyleChanged(_:)), collapses: true)
    }

    private func addArrowFlip(_ ov: OverlayView) {
        beginGroup(divider: !isCompact)
        addToggle(L("Flip"), symbol: isCompact ? "arrow.left.arrow.right" : nil,
                  isOn: editingAnnotation?.arrowReversed ?? ov.arrowReversed) { [weak self, weak ov] isOn in
            if let ann = self?.editingAnnotation {
                self?.ensureSnapshot()
                ann.arrowReversed = isOn
                ov?.cachedCompositedImage = nil
            }
            ov?.arrowReversed = isOn
            UserDefaults.standard.set(isOn, forKey: "arrowReversed")
            ov?.needsDisplay = true
        }
    }

    private func addShapeFillSegment(_ tool: AnnotationTool, _ ov: OverlayView) {
        beginGroup(divider: !isCompact)
        addSegments(RectFillStyle.allCases.map { .init(image: Self.shapeFillImage($0, oval: tool == .ellipse)) },
                    selected: (editingAnnotation?.rectFillStyle ?? ov.currentRectFillStyle).rawValue,
                    action: #selector(shapeFillChanged(_:)), collapses: true)
    }

    private func addCornerRadiusSlider(_ ov: OverlayView) {
        beginGroup()
        if isCompact { addGlyphLabel("app", L("Radius")) } else { addLabel(L("Radius")) }
        let value = editingAnnotation?.rectCornerRadius ?? ov.currentRectCornerRadius
        addSlider(value, 0...30, width: 72, action: #selector(cornerRadiusChanged(_:))).setAccessibilityLabel(L("Radius"))
        addValue("\(Int(value))px", width: 27, tag: 996)
    }

    private func addPencilOptions(_ ov: OverlayView) {
        beginGroup()
        addSegments([L("None"), L("Smooth"), L("Refined")].map { .init(label: $0) },
                    selected: ov.pencilSmoothMode, action: #selector(pencilSmoothModeChanged(_:)), collapses: true)
        beginGroup()
        addToggle(L("Pressure"), isOn: ov.pencilPressureEnabled) { [weak ov] isOn in
            ov?.pencilPressureEnabled = isOn
            UserDefaults.standard.set(isOn, forKey: "pencilPressureEnabled")
        }
    }

    private func addSmartMarkerToggle(_ ov: OverlayView) {
        beginGroup()
        addToggle(L("Smart"), isOn: ov.smartMarkerEnabled) { [weak ov, weak self] isOn in
            ov?.smartMarkerEnabled = isOn
            UserDefaults.standard.set(isOn, forKey: "smartMarkerEnabled")
            ov?.updateCursorForCurrentTool()
            ov?.needsDisplay = true
            // Rebuild to update stroke slider enabled state
            self?.rebuild(for: .marker)
            ov?.refreshToolOptionsChip()
        }
        // The stroke follows the text height while Smart is on.
        if ov.smartMarkerEnabled {
            for control in strokeControls {
                (control as? NSSlider)?.isEnabled = false
                control.alphaValue = 0.35
            }
        }
    }

    private func addNumberOptions(_ ov: OverlayView) {
        beginGroup()
        addSegments(["1", "I", "A", "a"].map { .init(label: $0) }, selected: ov.currentNumberFormat.rawValue,
                    action: #selector(numberFormatChanged(_:)))
        beginGroup()
        addLabel(L("Start:"))
        let stepper = NSStepper()
        stepper.controlSize = .small
        stepper.minValue = 1
        stepper.maxValue = 999
        stepper.integerValue = ov.numberStartAt
        stepper.target = self
        stepper.action = #selector(numberStartChanged(_:))
        stepper.frame.size = NSSize(width: 17, height: 22)
        addValue(ov.currentNumberFormat.format(ov.numberStartAt), width: 34, tag: 999)
        add(stepper)
    }

    private func addTextOptions(_ ov: OverlayView) {
        let editor = ov.textEditor
        beginGroup()
        let font = addPill(editor.fontFamily, chevron: true, toolTip: L("Font"), action: #selector(fontFamilyClicked(_:)))
        font.frame.size.width = min(130, max(68, font.naturalWidth))
        beginGroup(divider: false)
        let bold = NSFont.systemFont(ofSize: 12, weight: .bold)
        let italic = NSFontManager.shared.convert(NSFont.systemFont(ofSize: 12, weight: .semibold), toHaveTrait: .italicFontMask)
        for (label, symbol, name, isOn, action, tag) in [
            ("B", String?.none, L("Bold"), editor.bold, #selector(boldToggled), 980),
            ("I", nil, L("Italic"), editor.italic, #selector(italicToggled), 981),
            ("U", "underline", L("Underline"), editor.underline, #selector(underlineToggled), 982),
            ("S", "strikethrough", L("Strikethrough"), editor.strikethrough, #selector(strikethroughToggled), 983),
        ] {
            let button = addPill(label, symbol: symbol, toggles: true, isOn: isOn, quiet: true, tag: tag, gap: 1, action: action)
            button.titleFont = label == "I" ? italic : bold
            button.setAccessibilityLabel(name)
            button.toolTip = name
            button.frame.size.width = 25
        }
        beginGroup()
        for (symbol, name, alignment) in [("text.alignleft", L("Left"), NSTextAlignment.left), ("text.aligncenter", L("Center"), .center),
                                          ("text.alignright", L("Right"), .right)] {
            let button = addPill(name, symbol: symbol, toggles: true, isOn: editor.alignment == alignment, quiet: true,
                                 tag: alignment.rawValue, gap: 1, action: #selector(alignmentChanged(_:)))
            button.toolTip = name
            button.frame.size.width = 25
        }
        beginGroup()
        for (title, action) in [("−", #selector(fontSizeDecreased)), ("+", #selector(fontSizeIncreased))] {
            let button = addPill(title, action: action)
            button.titleFont = NSFont.systemFont(ofSize: 14, weight: .medium)
            button.isContinuous = true
            (button.cell as? NSButtonCell)?.setPeriodicDelay(0.3, interval: 0.05)
            button.frame.size.width = 24
            if title == "−" { addValue("\(Int(editor.fontSize))", width: 26, tag: 998).alignment = .center }
        }
        beginGroup()
        addPill(L("Fill"), toggles: true, isOn: editor.bgEnabled, action: #selector(textBgToggled(_:)))
        addWell(editor.bgColor, isActive: editor.bgEnabled, tag: 975, action: #selector(textBgColorClicked(_:)))
        beginGroup(divider: false)
        addPill(L("Outline"), toggles: true, isOn: editor.outlineEnabled, action: #selector(textOutlineToggled(_:)))
        addWell(editor.outlineColor, isActive: editor.outlineEnabled, tag: 976, action: #selector(textOutlineColorClicked(_:)))
        beginGroup(divider: false)
        addPill(L("Stroke"), toggles: true, isOn: editor.glyphStrokeEnabled, action: #selector(textGlyphStrokeToggled(_:)))
        addWell(editor.glyphStrokeColor, isActive: editor.glyphStrokeEnabled, tag: 977, action: #selector(textGlyphStrokeColorClicked(_:)))
    }

    private func addMeasureOptions(_ ov: OverlayView) {
        beginGroup()
        addSegments([.init(label: "px"), .init(label: "pt")], selected: ov.currentMeasureInPoints ? 1 : 0, action: #selector(measureUnitChanged(_:)))
        beginGroup()
        addToggle(L("Limit to selection"), isOn: ov.currentMeasureClampToSelection) { [weak ov] isOn in
            ov?.currentMeasureClampToSelection = isOn
            UserDefaults.standard.set(isOn, forKey: "measureClampToSelection")
        }
        beginGroup(divider: false)
        addLabel(L("Hold 1 auto-vertical  ·  Hold 2 auto-horizontal")).textColor = ToolbarLayout.iconColor.withAlphaComponent(0.4)
    }

    private func addStampOptions(_ ov: OverlayView) {
        // Size slider — sets the default placement size; resizes the selected stamp when
        // editing. Skipped for capture stamps ("Add Capture" images), which are usually far
        // larger than the slider range — those resize via their handles instead.
        if editingAnnotation?.isCaptureStamp != true {
            beginGroup()
            if !isCompact { addLabel(L("Size")) }
            let size: CGFloat
            if let ann = editingAnnotation, ann.tool == .stamp {
                size = max(ann.boundingRect.width, ann.boundingRect.height)
            } else {
                size = ov.currentStampSize
            }
            let slider = addSlider(size, 16...256, width: 80, action: #selector(stampSizeChanged(_:)))
            slider.setAccessibilityLabel(L("Size"))
            slider.toolTip = L("Size")
            addValue("\(Int(size))px", width: 36, tag: 989)
        }
        for (index, emoji) in StampEmojis.common.enumerated() {
            // Short runs, so the emoji wrap in narrow windows.
            if index % 4 == 0 { beginGroup(divider: index == 0, gap: 0) }
            let button = addPill(emoji, quiet: true, gap: 0, action: #selector(quickEmojiClicked(_:)))
            button.titleFont = NSFont.systemFont(ofSize: 16)
            button.frame.size = NSSize(width: 26, height: 26)
        }
        beginGroup()
        addPill(L("More Emojis"), symbol: "face.smiling", toolTip: L("More Emojis"), action: #selector(moreEmojisClicked(_:)))
        addPill(L("Load Image"), symbol: "photo", toolTip: L("Load Image"), action: #selector(loadImageClicked))
    }

    private func addRedactOptions(_ ov: OverlayView) {
        beginGroup()
        let mode: CensorMode
        if let ann = editingAnnotation, ann.tool == .pixelate || ann.tool == .blur {
            mode = ann.censorMode
        } else {
            mode = CensorMode(rawValue: UserDefaults.standard.integer(forKey: "censorMode")) ?? .pixelate
        }
        addSegments(CensorMode.allCases.map { .init(label: L($0.label)) }, selected: mode.rawValue,
                    action: #selector(censorModeChanged(_:)), collapses: true)
        beginGroup()
        if !isCompact { addLabel(L("Draw:")) }
        addSegments([.init(label: L("All")), .init(label: L("Text Only"))],
                    selected: UserDefaults.standard.bool(forKey: "censorTextOnly") ? 1 : 0, action: #selector(drawModeChanged(_:)))
        beginGroup()
        addLabel(L("Auto:"))
        addPill(L("All Text"), action: #selector(redactAllTextClicked))
        addPill(L("PII"), action: #selector(redactPIIClicked))
        let types = addPill("", chevron: true, gap: 1, action: #selector(redactTypesClicked(_:)))
        types.frame.size.width = 18
        types.setAccessibilityLabel("\(L("PII")) \(L("Options"))")
        types.toolTip = L("Options")
        beginGroup(divider: false)
        addPill(L("Faces"), action: #selector(redactFacesClicked))
        addPill(L("People"), action: #selector(redactPeopleClicked))
    }

    private func addBeautifyOptions(_ ov: OverlayView) {
        let isSnap = ov.selectionIsWindowSnap
        let isOn = ov.beautifyEnabled
        // The effect's switch comes first, so its state and the way out are immediately visible.
        beginGroup()
        addPill(L("Beautify"), toggles: true, isOn: isOn, action: #selector(beautifyToggleChanged(_:)))
        let background = addPill(L("Gradient Style"), chevron: true, tag: 995, toolTip: L("Gradient Style"), action: #selector(beautifyGradientClicked(_:)))
        background.preview = Self.gradientSwatchImage(styleIndex: ov.beautifyStyleIndex, size: 18)
        background.isEnabled = isOn
        background.frame.size.width = background.naturalWidth
        // Window frame or rounded corners — snapped windows always keep their own chrome.
        if !isSnap {
            beginGroup()
            addSegments([.init(image: Self.beautifyModeImage(window: true)), .init(image: Self.beautifyModeImage(window: false), toolTip: L("Rounded"))],
                        selected: ov.beautifyMode == .window ? 0 : 1, action: #selector(beautifyModeChanged(_:))).isEnabled = isOn
        }
        func slider(_ title: String, _ value: CGFloat, _ range: ClosedRange<Double>, _ action: Selector, divider: Bool = false) {
            beginGroup(divider: divider)
            let label = addLabel(title)
            label.alphaValue = isOn ? 1 : 0.4
            let slider = addSlider(value, range, width: 66, action: action)
            slider.isEnabled = isOn
            slider.setAccessibilityLabel(title)
        }
        slider(L("Padding"), ov.beautifyPadding, 16...96, #selector(beautifyPaddingChanged(_:)), divider: true)
        // Hidden for snapped windows: native corners are baked in.
        if !isSnap { slider(L("Radius"), ov.beautifyCornerRadius, 0...30, #selector(beautifyCornerChanged(_:))) }
        slider(L("Shadow"), ov.beautifyShadowRadius, 0...100, #selector(beautifyShadowChanged(_:)))
        // Only custom image backgrounds can be blurred.
        if ov.beautifyStyleIndex == -1 { slider(L("Blur"), ov.beautifyBackgroundBlur, 0...50, #selector(beautifyBlurChanged(_:))) }
    }

    // MARK: - Segment preview images

    private static func beautifyModeImage(window: Bool) -> NSImage {
        NSImage(size: NSSize(width: 20, height: 16), flipped: false) { _ in
            let shape = NSRect(x: 2.5, y: 2, width: 15, height: 12)
            let outline = NSBezierPath(roundedRect: shape, xRadius: window ? 2 : 4, yRadius: window ? 2 : 4)
            outline.lineWidth = 1.4
            NSColor.black.setStroke()
            outline.stroke()
            if window {
                NSColor.black.setFill()
                NSRect(x: shape.minX, y: shape.maxY - 3.6, width: shape.width, height: 1.2).fill()
            }
            return true
        }
    }

    private static func lineStyleImage(_ style: LineStyle) -> NSImage {
        let size = NSSize(width: 28, height: 16)
        return NSImage(size: size, flipped: false) { _ in
            let path = NSBezierPath()
            path.lineWidth = 2
            path.lineCapStyle = .round
            style.apply(to: path)
            ToolbarLayout.iconColor.setStroke()
            path.move(to: NSPoint(x: 4, y: size.height / 2))
            path.line(to: NSPoint(x: size.width - 4, y: size.height / 2))
            path.stroke()
            return true
        }
    }

    private static func arrowStyleImage(_ style: ArrowStyle) -> NSImage {
        let size = NSSize(width: 24, height: 16)
        return NSImage(size: size, flipped: false) { _ in
            let mid = size.height / 2
            let from = NSPoint(x: 3, y: mid)
            let to = NSPoint(x: size.width - 3, y: mid)
            ToolbarLayout.iconColor.setStroke()
            ToolbarLayout.iconColor.setFill()

            switch style {
            case .single:
                let path = NSBezierPath()
                path.lineWidth = 1.5
                path.move(to: from)
                path.line(to: NSPoint(x: to.x - 4, y: mid))
                path.stroke()
                let head = NSBezierPath()
                head.move(to: to)
                head.line(to: NSPoint(x: to.x - 5, y: mid + 3))
                head.line(to: NSPoint(x: to.x - 5, y: mid - 3))
                head.close()
                head.fill()
            case .thick:
                // Thick shaft stops before the head
                let path = NSBezierPath()
                path.lineWidth = 2.5
                path.move(to: from)
                path.line(to: NSPoint(x: to.x - 6, y: mid))
                path.stroke()
                let head = NSBezierPath()
                head.move(to: to)
                head.line(to: NSPoint(x: to.x - 7, y: mid + 5))
                head.line(to: NSPoint(x: to.x - 7, y: mid - 5))
                head.close()
                head.fill()
            case .double:
                let path = NSBezierPath()
                path.lineWidth = 1.5
                path.move(to: NSPoint(x: from.x + 4, y: mid))
                path.line(to: NSPoint(x: to.x - 4, y: mid))
                path.stroke()
                // Left arrowhead (pointing left)
                let headL = NSBezierPath()
                headL.move(to: from)
                headL.line(to: NSPoint(x: from.x + 5, y: mid + 3))
                headL.line(to: NSPoint(x: from.x + 5, y: mid - 3))
                headL.close()
                headL.fill()
                // Right arrowhead (pointing right)
                let headR = NSBezierPath()
                headR.move(to: to)
                headR.line(to: NSPoint(x: to.x - 5, y: mid + 3))
                headR.line(to: NSPoint(x: to.x - 5, y: mid - 3))
                headR.close()
                headR.fill()
            case .open:
                let path = NSBezierPath()
                path.lineWidth = 1.5
                path.move(to: from)
                path.line(to: to)
                path.move(to: NSPoint(x: to.x - 5, y: mid + 3))
                path.line(to: to)
                path.line(to: NSPoint(x: to.x - 5, y: mid - 3))
                path.stroke()
            case .tail:
                // Filled circle at the start matches what the renderer actually draws.
                let tailR: CGFloat = 2.6
                let tailCircle = NSBezierPath(ovalIn: NSRect(
                    x: from.x - tailR, y: mid - tailR,
                    width: tailR * 2, height: tailR * 2))
                tailCircle.fill()
                let path = NSBezierPath()
                path.lineWidth = 1.5
                path.move(to: NSPoint(x: from.x + tailR, y: mid))
                path.line(to: NSPoint(x: to.x - 4, y: mid))
                path.stroke()
                let head = NSBezierPath()
                head.move(to: to)
                head.line(to: NSPoint(x: to.x - 5, y: mid + 3))
                head.line(to: NSPoint(x: to.x - 5, y: mid - 3))
                head.close()
                head.fill()
            case .sketchy:
                // Wobbly shaft + open chevron head with a slight hand-drawn bow.
                let nose = NSPoint(x: to.x - 1, y: mid)
                let shaft = NSBezierPath()
                shaft.lineWidth = 1.6
                shaft.lineCapStyle = .round
                shaft.lineJoinStyle = .round
                shaft.move(to: NSPoint(x: from.x, y: mid - 0.5))
                shaft.curve(
                    to: NSPoint(x: to.x - 6.5, y: mid + 0.3),
                    controlPoint1: NSPoint(x: from.x + 5, y: mid - 1.6),
                    controlPoint2: NSPoint(x: to.x - 11, y: mid + 1.6))
                shaft.stroke()
                // Upper chevron leg with a tiny outward bow.
                let upper = NSBezierPath()
                upper.lineWidth = 1.6
                upper.lineCapStyle = .round
                upper.move(to: nose)
                upper.curve(
                    to: NSPoint(x: to.x - 6.5, y: mid + 3.5),
                    controlPoint1: NSPoint(x: to.x - 3.5, y: mid + 1.4),
                    controlPoint2: NSPoint(x: to.x - 4.6, y: mid + 2.2))
                upper.stroke()
                // Lower chevron leg with a slightly different bow.
                let lower = NSBezierPath()
                lower.lineWidth = 1.6
                lower.lineCapStyle = .round
                lower.move(to: nose)
                lower.curve(
                    to: NSPoint(x: to.x - 6.5, y: mid - 3.5),
                    controlPoint1: NSPoint(x: to.x - 3.5, y: mid - 1.6),
                    controlPoint2: NSPoint(x: to.x - 4.4, y: mid - 2.4))
                lower.stroke()
            }
            return true
        }
    }

    private static func shapeFillImage(_ style: RectFillStyle, oval: Bool) -> NSImage {
        let size = NSSize(width: 22, height: 16)
        return NSImage(size: size, flipped: false) { _ in
            let r = NSRect(x: 3, y: 2, width: size.width - 6, height: size.height - 4)
            let path = oval ? NSBezierPath(ovalIn: r) : NSBezierPath(roundedRect: r, xRadius: 2, yRadius: 2)
            path.lineWidth = 1.5
            switch style {
            case .stroke:
                ToolbarLayout.iconColor.setStroke()
                path.stroke()
            case .strokeAndFill:
                ToolbarLayout.iconColor.withAlphaComponent(0.4).setFill()
                path.fill()
                ToolbarLayout.iconColor.setStroke()
                path.stroke()
            case .fill:
                ToolbarLayout.iconColor.setFill()
                path.fill()
            }
            return true
        }
    }

    private static func gradientSwatchImage(styleIndex: Int, size: CGFloat) -> NSImage {
        // Custom image background swatch
        if styleIndex == -1 {
            if let data = UserDefaults.standard.data(forKey: "beautifyCustomBgImageData"),
               let img = NSImage(data: data) {
                return NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
                    let r = NSRect(x: 0, y: 0, width: size, height: size)
                    let path = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
                    NSGraphicsContext.saveGraphicsState()
                    path.addClip()
                    img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1.0)
                    NSGraphicsContext.restoreGraphicsState()
                    ToolbarLayout.iconColor.withAlphaComponent(0.3).setStroke()
                    path.lineWidth = 0.5
                    path.stroke()
                    return true
                }
            }
            return NSImage(size: NSSize(width: size, height: size))
        }
        let styles = BeautifyRenderer.styles
        guard styleIndex >= 0, styleIndex < styles.count else {
            return NSImage(size: NSSize(width: size, height: size))
        }
        let style = styles[styleIndex]
        // Use mesh rendering on macOS 15+ for mesh styles
        if #available(macOS 15.0, *), let mesh = style.meshDef,
           let meshImg = BeautifyRenderer.renderMeshSwatch(mesh, size: size) {
            return NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
                let r = NSRect(x: 0, y: 0, width: size, height: size)
                let path = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
                NSGraphicsContext.saveGraphicsState()
                path.addClip()
                meshImg.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1.0)
                NSGraphicsContext.restoreGraphicsState()
                ToolbarLayout.iconColor.withAlphaComponent(0.3).setStroke()
                path.lineWidth = 0.5
                path.stroke()
                return true
            }
        }
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            let r = NSRect(x: 0, y: 0, width: size, height: size)
            let path = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
            if let grad = NSGradient(
                colors: style.stops.map { $0.0 },
                atLocations: style.stops.map { $0.1 },
                colorSpace: .deviceRGB)
            {
                grad.draw(in: path, angle: style.angle - 90)
            }
            ToolbarLayout.iconColor.withAlphaComponent(0.3).setStroke()
            path.lineWidth = 0.5
            path.stroke()
            return true
        }
    }


    // MARK: - Beautify Actions

    @objc private func beautifyModeChanged(_ sender: BarSegments) {
        guard let ov = overlayView else { return }
        ov.beautifyMode = sender.selectedSegment == 0 ? .window : .rounded
        UserDefaults.standard.set(ov.beautifyMode.rawValue, forKey: "beautifyMode")
        ov.needsDisplay = true
        ov.onContentChanged?()
    }

    @objc private func beautifyPaddingChanged(_ sender: NSSlider) {
        guard let ov = overlayView else { return }
        ov.beautifyPadding = CGFloat(sender.floatValue)
        UserDefaults.standard.set(sender.doubleValue, forKey: "beautifyPadding")
        ov.needsDisplay = true
        ov.onContentChanged?()
    }

    @objc private func beautifyCornerChanged(_ sender: NSSlider) {
        guard let ov = overlayView else { return }
        ov.beautifyCornerRadius = CGFloat(sender.floatValue)
        UserDefaults.standard.set(sender.doubleValue, forKey: "beautifyCornerRadius")
        ov.needsDisplay = true
        ov.onContentChanged?()
    }

    @objc private func beautifyShadowChanged(_ sender: NSSlider) {
        guard let ov = overlayView else { return }
        ov.beautifyShadowRadius = CGFloat(sender.floatValue)
        UserDefaults.standard.set(sender.doubleValue, forKey: "beautifyShadowRadius")
        ov.needsDisplay = true
        ov.onContentChanged?()
    }

    @objc private func beautifyBlurChanged(_ sender: NSSlider) {
        guard let ov = overlayView else { return }
        ov.beautifyBackgroundBlur = CGFloat(sender.floatValue)
        UserDefaults.standard.set(sender.doubleValue, forKey: "beautifyBgBlur")
        ov.cachedCompositedImage = nil
        ov.needsDisplay = true
        ov.onContentChanged?()
    }

    func updateBeautifySwatch(styleIndex: Int) {
        (viewWithTag(995) as? BarPillButton)?.preview = Self.gradientSwatchImage(styleIndex: styleIndex, size: 18)
    }

    @objc private func beautifyGradientClicked(_ sender: NSButton) {
        if PopoverHelper.toggleClosedIfOpen() { return }
        guard let ov = overlayView else { return }
        let swatchBtn = viewWithTag(995) as? NSButton ?? sender
        ov.showBeautifyGradientPopover(anchorView: swatchBtn)
    }

    @objc private func beautifyToggleChanged(_ sender: NSButton) {
        guard let ov = overlayView else { return }
        ov.setBeautifyEnabled(sender.state == .on)
        ov.rebuildToolbarLayout()
    }

    // MARK: - Actions

    @objc private func strokeSliderChanged(_ sender: NSSlider) {
        guard let ov = overlayView else { return }
        var val = CGFloat(sender.floatValue)
        if let ann = editingAnnotation {
            ensureSnapshot()
            if ann.tool == .loupe {
                val = max(40, val)
                let rect = ann.boundingRect
                let center = NSPoint(x: rect.midX, y: rect.midY)
                ann.startPoint = NSPoint(x: center.x - val / 2, y: center.y - val / 2)
                ann.endPoint = NSPoint(x: center.x + val / 2, y: center.y + val / 2)
                ann.strokeWidth = val
                ann.bakedBlurNSImage = nil
                ann.bakeLoupe()
            } else {
                ann.strokeWidth = val
            }
            ov.cachedCompositedImage = nil
        }
        // Always update the global default so the last-picked stroke sticks
        // for the next capture, whether or not an annotation was being edited.
        if let tool = currentTool { ov.setActiveStrokeWidth(val, for: tool) }
        if let label = viewWithTag(997) as? NSTextField {
            label.stringValue = currentTool == .loupe ? "\(Int(val))" : "\(Int(val))px"
        }
        ov.refreshToolOptionsChip()
        ov.needsDisplay = true
    }

    @objc private func stampSizeChanged(_ sender: NSSlider) {
        guard let ov = overlayView else { return }
        let val = min(256, max(16, CGFloat(sender.doubleValue)))
        if let ann = editingAnnotation, ann.tool == .stamp, !ann.isCaptureStamp {
            ensureSnapshot()
            // Resize around the center, preserving aspect ratio.
            let rect = ann.boundingRect
            let center = NSPoint(x: rect.midX, y: rect.midY)
            let aspect = rect.width / max(rect.height, 1)
            let w = aspect >= 1 ? val : val * aspect
            let h = aspect >= 1 ? val / aspect : val
            ann.startPoint = NSPoint(x: center.x - w / 2, y: center.y - h / 2)
            ann.endPoint = NSPoint(x: center.x + w / 2, y: center.y + h / 2)
            ov.cachedCompositedImage = nil
        }
        // Always update the default so the next stamp is placed at this size.
        ov.setActiveStampSize(val)
        if let label = viewWithTag(989) as? NSTextField {
            label.stringValue = "\(Int(val))px"
        }
        ov.needsDisplay = true
    }

    @objc private func loupeMagnificationChanged(_ sender: NSSlider) {
        guard let ov = overlayView else { return }
        let val = min(6.0, max(1.1, CGFloat(sender.doubleValue)))
        if let ann = editingAnnotation, ann.tool == .loupe {
            ensureSnapshot()
            ann.loupeMagnification = val
            // Keep the source circle framing exactly what the lens shows.
            ann.syncLoupeSourceToMagnification()
            ann.bakedBlurNSImage = nil
            ann.bakeLoupe()
            ov.cachedCompositedImage = nil
        }
        ov.setActiveLoupeMagnification(val)
        if let label = viewWithTag(994) as? NSTextField {
            label.stringValue = String(format: "%.1fx", val)
        }
        ov.needsDisplay = true
    }

    @objc private func highlightDimChanged(_ sender: NSSlider) {
        guard let ov = overlayView else { return }
        let val = min(0.95, max(0.1, CGFloat(sender.doubleValue)))
        if let ann = editingAnnotation, ann.tool == .highlight {
            // Editing a specific selected highlight.
            ensureSnapshot()
            ann.dimOpacity = val
            ov.cachedCompositedImage = nil
        } else {
            // Highlight tool active with no specific selection: the dim is a
            // single spotlight level, so apply it to every placed highlight live
            // (not just the next one). Highlight bakes nothing — invalidating the
            // cache re-renders the union dim at the new strength.
            var changed = false
            for ann in ov.annotations where ann.tool == .highlight {
                ann.dimOpacity = val
                changed = true
            }
            if changed { ov.cachedCompositedImage = nil }
        }
        UserDefaults.standard.set(Double(val), forKey: HighlightToolHandler.dimOpacityKey)
        if let label = viewWithTag(993) as? NSTextField {
            label.stringValue = "\(Int((val * 100).rounded()))%"
        }
        ov.needsDisplay = true
    }

    @objc private func highlightBorderChanged(_ sender: BarSegments) {
        guard let ov = overlayView else { return }
        let dashed = sender.selectedSegment == 1
        let style: LineStyle = dashed ? .dashed : .solid
        if let ann = editingAnnotation, ann.tool == .highlight {
            ensureSnapshot()
            ann.lineStyle = style
            ov.cachedCompositedImage = nil
        } else {
            var changed = false
            for ann in ov.annotations where ann.tool == .highlight {
                ann.lineStyle = style
                changed = true
            }
            if changed { ov.cachedCompositedImage = nil }
        }
        UserDefaults.standard.set(dashed, forKey: HighlightToolHandler.dashedBorderKey)
        ov.needsDisplay = true
    }

    @objc private func lineStyleChanged(_ sender: BarSegments) {
        guard let ov = overlayView else { return }
        if let style = LineStyle(rawValue: sender.selectedSegment) {
            if let ann = editingAnnotation {
                ensureSnapshot()
                ann.lineStyle = style
                ov.cachedCompositedImage = nil
            }
            ov.currentLineStyle = style
            UserDefaults.standard.set(style.rawValue, forKey: "currentLineStyle")
            ov.needsDisplay = true
        }
    }

    @objc private func arrowStyleChanged(_ sender: BarSegments) {
        guard let ov = overlayView else { return }
        if let style = ArrowStyle(rawValue: sender.selectedSegment) {
            if let ann = editingAnnotation {
                ensureSnapshot()
                ann.arrowStyle = style
                ov.cachedCompositedImage = nil
            }
            ov.currentArrowStyle = style
            UserDefaults.standard.set(style.rawValue, forKey: "currentArrowStyle")
            ov.needsDisplay = true
        }
    }

    @objc private func shapeFillChanged(_ sender: BarSegments) {
        guard let ov = overlayView else { return }
        if let style = RectFillStyle(rawValue: sender.selectedSegment) {
            if let ann = editingAnnotation {
                ensureSnapshot()
                ann.rectFillStyle = style
                ov.cachedCompositedImage = nil
            }
            ov.currentRectFillStyle = style
            UserDefaults.standard.set(style.rawValue, forKey: "currentRectFillStyle")
            ov.needsDisplay = true
        }
    }

    @objc private func cornerRadiusChanged(_ sender: NSSlider) {
        guard let ov = overlayView else { return }
        let val = CGFloat(sender.floatValue)
        if let ann = editingAnnotation {
            ensureSnapshot()
            ann.rectCornerRadius = val
            ov.cachedCompositedImage = nil
        }
        ov.currentRectCornerRadius = val
        UserDefaults.standard.set(sender.doubleValue, forKey: "currentRectCornerRadius")
        if let label = viewWithTag(996) as? NSTextField {
            label.stringValue = "\(Int(val))px"
        }
        ov.needsDisplay = true
    }

    @objc private func censorModeChanged(_ sender: BarSegments) {
        guard let mode = CensorMode(rawValue: sender.selectedSegment) else { return }
        UserDefaults.standard.set(mode.rawValue, forKey: "censorMode")
        if let ann = editingAnnotation, ann.tool == .pixelate || ann.tool == .blur {
            ensureSnapshot()
            ann.censorMode = mode
            // Clear the baked image so bakePixelate re-runs with the new mode.
            ann.bakedBlurNSImage = nil
            ann.bakePixelate()
            overlayView?.cachedCompositedImage = nil
            overlayView?.needsDisplay = true
        }
        overlayView?.refreshToolOptionsChip()
    }

    @objc private func numberFormatChanged(_ sender: BarSegments) {
        guard let ov = overlayView else { return }
        if let fmt = NumberFormat(rawValue: sender.selectedSegment) {
            ov.currentNumberFormat = fmt
            UserDefaults.standard.set(fmt.rawValue, forKey: "numberFormat")
            // Update start value preview to match new format
            if let label = viewWithTag(999) as? NSTextField {
                label.stringValue = fmt.format(ov.numberStartAt)
            }
            ov.needsDisplay = true
        }
    }

    @objc private func numberStartChanged(_ sender: NSStepper) {
        guard let ov = overlayView else { return }
        ov.numberStartAt = sender.integerValue
        UserDefaults.standard.set(sender.integerValue, forKey: "numberStartAt")
        // Update value label
        if let label = viewWithTag(999) as? NSTextField {
            label.stringValue = ov.currentNumberFormat.format(sender.integerValue)
        }
        ov.needsDisplay = true
    }



    @objc private func boldToggled() { overlayView?.textEditor.toggleBold(); overlayView.map { $0.applyTextFormattingToSelectedAnnotations(); $0.needsDisplay = true; rebuild(for: $0.currentTool) } }
    @objc private func italicToggled() { overlayView?.textEditor.toggleItalic(); overlayView.map { $0.applyTextFormattingToSelectedAnnotations(); $0.needsDisplay = true; rebuild(for: $0.currentTool) } }
    @objc private func underlineToggled() { overlayView?.textEditor.toggleUnderline(); overlayView.map { $0.applyTextFormattingToSelectedAnnotations(); $0.needsDisplay = true; rebuild(for: $0.currentTool) } }
    @objc private func strikethroughToggled() { overlayView?.textEditor.toggleStrikethrough(); overlayView.map { $0.applyTextFormattingToSelectedAnnotations(); $0.needsDisplay = true; rebuild(for: $0.currentTool) } }

    @objc private func measureUnitChanged(_ sender: BarSegments) {
        guard let ov = overlayView else { return }
        ov.currentMeasureInPoints = sender.selectedSegment == 1
        UserDefaults.standard.set(ov.currentMeasureInPoints, forKey: "measureInPoints")
        ov.needsDisplay = true
    }

    @objc private func quickEmojiClicked(_ sender: NSButton) {
        guard let ov = overlayView else { return }
        ov.currentStampImage = StampEmojis.renderEmoji(sender.title)
        ov.currentStampEmoji = sender.title
        ov.needsDisplay = true
    }

    @objc private func moreEmojisClicked(_ sender: NSButton) {
        if PopoverHelper.toggleClosedIfOpen() { return }
        guard let ov = overlayView else { return }
        ov.showEmojiPopover(anchorView: sender)
    }

    @objc private func loadImageClicked() {
        guard let ov = overlayView else { return }
        StampEmojis.loadStampImage { [weak ov] image in
            ov?.currentStampImage = image
            ov?.currentStampEmoji = nil
            ov?.needsDisplay = true
        }
    }

    @objc private func drawModeChanged(_ sender: BarSegments) {
        UserDefaults.standard.set(sender.selectedSegment == 1, forKey: "censorTextOnly")
    }

    @objc private func pencilSmoothModeChanged(_ sender: BarSegments) {
        let mode = sender.selectedSegment
        overlayView?.pencilSmoothMode = mode
        UserDefaults.standard.set(mode, forKey: "pencilSmoothMode")
    }

    @objc private func redactAllTextClicked() {
        overlayView?.performRedactAllText()
    }

    @objc private func redactPIIClicked() {
        overlayView?.performAutoRedact()
    }

    @objc private func redactFacesClicked() {
        overlayView?.performRedactFaces()
    }

    @objc private func redactPeopleClicked() {
        overlayView?.performRedactPeople()
    }

    @objc private func redactTypesClicked(_ sender: NSView) {
        if PopoverHelper.toggleClosedIfOpen() { return }
        guard let ov = overlayView else { return }
        ov.showRedactTypePopover(anchorRect: .zero, anchorView: sender)
    }

    @objc private func fontFamilyClicked(_ sender: NSButton) {
        // Toggle: close if already open
        if PopoverHelper.toggleClosedIfOpen() { return }
        guard let ov = overlayView else { return }
        let picker = FontPickerView(selectedFamily: ov.textEditor.fontFamily)
        picker.onSelect = { [weak ov] family in
            guard let ov = ov else { return }
            ov.textEditor.fontFamily = family
            UserDefaults.standard.set(family, forKey: "textFontFamily")
            ov.textEditor.applyFontSizeChange()
            ov.applyTextFormattingToSelectedAnnotations()
            ov.rebuildToolbarLayout()
            ov.needsDisplay = true
            PopoverHelper.dismiss()
        }
        PopoverHelper.show(picker, size: picker.preferredSize, relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
        DispatchQueue.main.async {
            picker.scrollToTop()
        }
    }

    @objc private func alignmentChanged(_ sender: NSButton) {
        guard let ov = overlayView else { return }
        if let align = NSTextAlignment(rawValue: sender.tag) {
            ov.textEditor.alignment = align
            ov.textEditor.applyAlignment()
            ov.applyTextFormattingToSelectedAnnotations()
            // Update all alignment buttons — only the selected one should be on
            for case let btn as BarPillButton in subviews where btn.action == #selector(alignmentChanged(_:)) {
                btn.state = btn.tag == align.rawValue ? .on : .off
            }
            ov.needsDisplay = true
        }
    }

    @objc private func fontSizeDecreased() {
        guard let ov = overlayView else { return }
        ov.textEditor.fontSize = max(8, ov.textEditor.fontSize - 1)
        UserDefaults.standard.set(Double(ov.textEditor.fontSize), forKey: "textFontSize")
        ov.textEditor.applyFontSizeChange()
        ov.textEditor.resizeToFit()
        ov.applyTextFormattingToSelectedAnnotations()
        if let label = viewWithTag(998) as? NSTextField { label.stringValue = "\(Int(ov.textEditor.fontSize))" }
        ov.refreshToolOptionsChip()
        ov.needsDisplay = true
    }

    @objc private func fontSizeIncreased() {
        guard let ov = overlayView else { return }
        ov.textEditor.fontSize = min(200, ov.textEditor.fontSize + 1)
        UserDefaults.standard.set(Double(ov.textEditor.fontSize), forKey: "textFontSize")
        ov.textEditor.applyFontSizeChange()
        ov.textEditor.resizeToFit()
        ov.applyTextFormattingToSelectedAnnotations()
        if let label = viewWithTag(998) as? NSTextField { label.stringValue = "\(Int(ov.textEditor.fontSize))" }
        ov.refreshToolOptionsChip()
        ov.needsDisplay = true
    }

    @objc private func textBgToggled(_ sender: NSButton) {
        guard let ov = overlayView else { return }
        ov.textEditor.bgEnabled = sender.state == .on
        UserDefaults.standard.set(ov.textEditor.bgEnabled, forKey: "textBgEnabled")
        // Update swatch opacity
        (viewWithTag(975) as? BarColorWell)?.isActive = ov.textEditor.bgEnabled
        ov.applyTextBgOutlineToSelectedAnnotations()
        ov.needsDisplay = true
    }

    @objc private func textOutlineToggled(_ sender: NSButton) {
        guard let ov = overlayView else { return }
        ov.textEditor.outlineEnabled = sender.state == .on
        UserDefaults.standard.set(ov.textEditor.outlineEnabled, forKey: "textOutlineEnabled")
        (viewWithTag(976) as? BarColorWell)?.isActive = ov.textEditor.outlineEnabled
        ov.applyTextBgOutlineToSelectedAnnotations()
        ov.needsDisplay = true
    }

    @objc private func textBgColorClicked(_ sender: NSButton) {
        if PopoverHelper.toggleClosedIfOpen() { return }
        guard let ov = overlayView else { return }
        ov.showColorPickerPopover(target: .textBg, anchorView: sender)
    }

    @objc private func textOutlineColorClicked(_ sender: NSButton) {
        if PopoverHelper.toggleClosedIfOpen() { return }
        guard let ov = overlayView else { return }
        ov.showColorPickerPopover(target: .textOutline, anchorView: sender)
    }

    @objc private func textGlyphStrokeToggled(_ sender: NSButton) {
        guard let ov = overlayView else { return }
        ov.textEditor.glyphStrokeEnabled = sender.state == .on
        UserDefaults.standard.set(ov.textEditor.glyphStrokeEnabled, forKey: "textGlyphStrokeEnabled")
        (viewWithTag(977) as? BarColorWell)?.isActive = ov.textEditor.glyphStrokeEnabled
        ov.applyGlyphStrokeToLiveTextView()
        ov.applyTextBgOutlineToSelectedAnnotations()
        ov.needsDisplay = true
    }

    @objc private func textGlyphStrokeColorClicked(_ sender: NSButton) {
        if PopoverHelper.toggleClosedIfOpen() { return }
        guard let ov = overlayView else { return }
        ov.showColorPickerPopover(target: .textGlyphStroke, anchorView: sender)
    }

    // MARK: - Annotation outline

    private func addOutlineControls(_ ov: OverlayView) {
        beginGroup(divider: !isCompact)
        let isOn = editingAnnotation.map { $0.outlineColor != nil } ?? UserDefaults.standard.bool(forKey: "annotationOutlineEnabled")
        addPill(L("Outline"), toggles: true, isOn: isOn, action: #selector(annotationOutlineToggled(_:)))
        addWell(editingAnnotation?.outlineColor ?? Self.savedOutlineColor, isActive: isOn, tag: 978,
                action: #selector(annotationOutlineColorClicked(_:)))
    }

    static var savedOutlineColor: NSColor {
        if let data = UserDefaults.standard.data(forKey: "annotationOutlineColor"),
           let c = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data) { return c }
        return .white
    }

    @objc private func annotationOutlineToggled(_ sender: NSButton) {
        guard let ov = overlayView else { return }
        let isOn = sender.state == .on
        UserDefaults.standard.set(isOn, forKey: "annotationOutlineEnabled")
        (viewWithTag(978) as? BarColorWell)?.isActive = isOn
        if let ann = editingAnnotation {
            ensureSnapshot()
            ann.outlineColor = isOn ? Self.savedOutlineColor : nil
            ov.cachedCompositedImage = nil
        }
        // Rebuild to update line style segment enabled state (rect/ellipse disable dashed/dotted with outline)
        let tool = editingAnnotation?.tool ?? ov.currentTool
        if tool == .rectangle || tool == .ellipse {
            if let ann = editingAnnotation {
                rebuild(forAnnotation: ann)
            } else {
                rebuild(for: tool)
            }
        }
        ov.needsDisplay = true
    }

    @objc private func annotationOutlineColorClicked(_ sender: NSButton) {
        if PopoverHelper.toggleClosedIfOpen() { return }
        guard let ov = overlayView else { return }
        ov.showColorPickerPopover(target: .annotationOutline, anchorView: sender)
    }

    // MARK: - Loupe outline color

    private func loupeOutlineColor(_ ov: OverlayView) -> NSColor {
        (editingAnnotation?.tool == .loupe ? editingAnnotation?.outlineColor : nil) ?? ov.currentLoupeOutlineColor
    }

    private func addLoupeOutlineControls(_ ov: OverlayView) {
        beginGroup()
        let isOn = editingAnnotation?.tool == .loupe ? editingAnnotation!.loupeOutlineEnabled : ov.currentLoupeOutlineEnabled
        addPill(L("Outline"), toggles: true, isOn: isOn, tag: 986, action: #selector(loupeOutlineToggled(_:)))
        addWell(loupeOutlineColor(ov), isActive: isOn, tag: 976, action: #selector(loupeOutlineColorClicked(_:)))
    }

    @objc private func loupeOutlineToggled(_ sender: NSButton) {
        guard let ov = overlayView else { return }
        let isOn = sender.state == .on
        ov.currentLoupeOutlineEnabled = isOn
        UserDefaults.standard.set(isOn, forKey: "loupeOutlineEnabled")
        (viewWithTag(976) as? BarColorWell)?.isActive = isOn
        if let ann = editingAnnotation, ann.tool == .loupe {
            ensureSnapshot()
            ann.loupeOutlineEnabled = isOn
            if isOn, ann.outlineColor == nil { ann.outlineColor = ov.currentLoupeOutlineColor }
            ov.invalidateLoupeCaches()
        }
        ov.needsDisplay = true
    }

    @objc private func loupeOutlineColorClicked(_ sender: NSButton) {
        if PopoverHelper.toggleClosedIfOpen() { return }
        guard let ov = overlayView else { return }
        ov.showColorPickerPopover(target: .loupeOutline, anchorView: sender)
    }

    @objc private func textCancelClicked() {
        overlayView?.cancelTextEditing()
    }

    @objc private func textConfirmClicked() {
        overlayView?.commitTextFieldIfNeeded()
    }
}

// Helper for toggle closures
private class ToggleHandler: NSObject {
    let action: (Bool) -> Void
    init(action: @escaping (Bool) -> Void) { self.action = action }
    @objc func toggled(_ sender: NSButton) { action(sender.state == .on) }
}
