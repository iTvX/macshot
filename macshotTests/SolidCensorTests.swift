import Cocoa
import XCTest

final class SolidCensorTests: XCTestCase {
    func testSolidCensorDoesNotExposePixelsThroughTranslucentSwatch() throws {
        let censor = Annotation(tool: .pixelate, startPoint: .zero, endPoint: NSPoint(x: 40, y: 40),
                                color: NSColor.black.withAlphaComponent(0.2), strokeWidth: 2)
        censor.censorMode = .solid
        let legacy = ImageProbe.makeImage(width: 40, height: 40) { _ in }
        for baked in [nil, legacy] {
            censor.bakedBlurNSImage = baked
            let rendered = ImageProbe.makeImage(width: 40, height: 40) { context in
                let graphics = NSGraphicsContext(cgContext: context, flipped: false)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = graphics
                censor.draw(in: graphics)
                NSGraphicsContext.restoreGraphicsState()
            }
            let pixel = try XCTUnwrap(ImageProbe.pixelColor(rendered, x: 20, y: 20))
            XCTAssertEqual(pixel.alphaComponent, 1, accuracy: 0.001)
        }
        censor.bakedBlurNSImage = nil
        censor.bakePixelate()
        let image = try XCTUnwrap(censor.bakedBlurNSImage)
        let color = try XCTUnwrap(ImageProbe.pixelColor(image, x: 20, y: 20))
        XCTAssertEqual(color.alphaComponent, 1, accuracy: 0.001)
    }

    @MainActor
    func testThinSolidRedactionsStayOpaqueInExport() throws {
        try withDefaults(["imageFormat": "png", "downscaleRetina": false]) {
            for size in [NSSize(width: 3, height: 40), NSSize(width: 40, height: 4)] {
                let image = ImageProbe.makeImage(width: 80, height: 80) { context in
                    context.setFillColor(CGColor(gray: 1, alpha: 1))
                    context.fill(CGRect(x: 0, y: 0, width: 80, height: 80))
                }
                let editor = EditorView(frame: NSRect(origin: .zero, size: image.size))
                editor.screenshotImage = image
                editor.applySelection(editor.bounds)
                let censor = Annotation(tool: .pixelate, startPoint: NSPoint(x: 20, y: 20),
                                        endPoint: NSPoint(x: 20 + size.width, y: 20 + size.height),
                                        color: .black, strokeWidth: 1)
                censor.censorMode = .solid
                editor.setAnnotations([censor])
                let exported = try XCTUnwrap(editor.captureSelectedRegion())
                let png = try XCTUnwrap(ImageEncoder.encode(exported))
                let pixels = try XCTUnwrap(NSBitmapImageRep(data: png))
                let color = try XCTUnwrap(pixels.colorAt(x: 21, y: 58)?.usingColorSpace(.sRGB))
                XCTAssertLessThan(color.redComponent, 0.01)
            }
        }
    }
}
