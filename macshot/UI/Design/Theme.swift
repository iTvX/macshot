import Cocoa

/// The measurements, type and colours every macshot surface shares.
///
/// Surfaces are neutral and quiet; colour is spent on one thing per surface — the
/// primary action, the active tool or a recording. Fills are derived from
/// `labelColor`, so they follow light and dark without separate palettes. Resolve
/// them while drawing (or inside `performAsCurrentDrawingAppearance`): alpha variants
/// of catalog colours freeze to the appearance current at the call.
enum Theme {

    // MARK: Shape

    enum Radius {
        /// Buttons, fields, small thumbnails.
        static let control: CGFloat = 7
        /// Tiles, grouped cards, thumbnails.
        static let card: CGFloat = 10
        /// Floating panels and bars.
        static let panel: CGFloat = 14
    }

    enum Space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
    }

    // MARK: Type

    enum Font {
        static let title = NSFont.systemFont(ofSize: 20, weight: .semibold)
        static let section = NSFont.systemFont(ofSize: 11, weight: .semibold)
        static let body = NSFont.systemFont(ofSize: 13)
        static let tile = NSFont.systemFont(ofSize: 12, weight: .medium)
        static let link = NSFont.systemFont(ofSize: 12)
        static let note = NSFont.systemFont(ofSize: 11)
        static let shortcut = NSFont.systemFont(ofSize: 11)
        static let number = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    }

    // MARK: Colour

    static var accent: NSColor { ToolbarLayout.accentColor }
    static let recording = NSColor.systemRed

    /// Resting fill of a tile or a quiet button.
    static func fill(hovered: Bool = false, pressed: Bool = false) -> NSColor {
        NSColor.labelColor.withAlphaComponent(pressed ? 0.16 : (hovered ? 0.11 : 0.055))
    }
    /// Fill behind something that only shows a surface while pointed at.
    static func hoverFill(hovered: Bool, pressed: Bool) -> NSColor {
        pressed ? fill(pressed: true) : (hovered ? NSColor.labelColor.withAlphaComponent(0.08) : .clear)
    }
    static var hairline: NSColor { NSColor.labelColor.withAlphaComponent(0.1) }
    /// Supporting text. `secondaryLabelColor` resolves to a blending colour inside
    /// visual-effect views and turns illegible when drawn directly.
    static var secondaryText: NSColor { NSColor.labelColor.withAlphaComponent(0.58) }

    /// Text and glyphs on `fill`: white, unless the colour is too light to carry it.
    static func foreground(on fill: NSColor) -> NSColor {
        guard let rgb = fill.usingColorSpace(.sRGB) else { return .white }
        let luminance = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
        return luminance > 0.72 ? NSColor.black.withAlphaComponent(0.85) : .white
    }

    // MARK: Glyphs

    /// The first of `names` this system has, tinted. SF Symbols differ between the
    /// macOS versions macshot supports, so callers may list fallbacks.
    static func symbol(_ names: String..., size: CGFloat, weight: NSFont.Weight = .regular,
                       color: NSColor) -> NSImage? {
        symbol(names, size: size, weight: weight, color: color)
    }

    static func symbol(_ names: [String], size: CGFloat, weight: NSFont.Weight = .regular,
                       color: NSColor) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        guard let glyph = names.lazy.compactMap({
            NSImage(systemSymbolName: $0, accessibilityDescription: nil)
        }).first?.withSymbolConfiguration(configuration) else { return nil }
        let resolved = color.usingColorSpace(.sRGB) ?? color
        return NSImage(size: glyph.size, flipped: false) { rect in
            glyph.draw(in: rect)
            resolved.setFill()
            // sourceIn, not sourceAtop: a translucent tint must replace the glyph's black.
            rect.fill(using: .sourceIn)
            return true
        }
    }
}

extension NSImage {
    /// Draw centred in `rect` at natural size, on whole points.
    func drawCentered(in rect: NSRect) {
        let origin = NSPoint(x: (rect.midX - size.width / 2).rounded(), y: (rect.midY - size.height / 2).rounded())
        draw(in: NSRect(origin: origin, size: size), from: .zero, operation: .sourceOver,
             fraction: 1, respectFlipped: true, hints: nil)
    }
}
