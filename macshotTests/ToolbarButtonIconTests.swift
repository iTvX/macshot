import AppKit
import XCTest

final class ToolbarButtonIconTests: XCTestCase {

    /// The text tool must not use a locale-sensitive SF Symbol: "textformat"
    /// renders as CJK characters on Chinese and Japanese systems.
    @MainActor
    func testTextToolUsesTheLocaleIndependentIcon() throws {
        try withDefaults(["enabledTools": [AnnotationTool.text.rawValue],
                          "knownToolRawValues": AnnotationTool.allCases.map(\.rawValue)]) {
            let text = try XCTUnwrap(ToolbarLayout.enabledTools().first { $0.tool == .text })
            XCTAssertEqual(text.symbol, "_custom.text")
        }
    }

    /// The custom "T" has to paint pixels, so the custom branch cannot silently
    /// fall back to an empty image.
    @MainActor
    func testCustomTextIconRendersGlyph() throws {
        let icon = try XCTUnwrap(ToolbarButtonView.customIcon(named: "_custom.text", pointSize: 15, color: .black))
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        icon.draw(in: NSRect(x: 0, y: 0, width: 32, height: 32))
        NSGraphicsContext.restoreGraphicsState()

        var opaque = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 {
                opaque += 1
            }
        }
        XCTAssertGreaterThan(opaque, 20, "text icon drew nothing")
        XCTAssertNil(ToolbarButtonView.customIcon(named: "textformat", pointSize: 15, color: .black))
    }
}
