import CoreGraphics
import XCTest

/// Scroll capture's stitching, end to end on synthetic pages: a long document
/// seen through a viewport with a pinned header, a pinned footer and a
/// scrollbar whose thumb moves. Every test compares the stitched image with the
/// page itself, row by row.
final class ScrollStitcherTests: XCTestCase {

    // MARK: - Synthetic page

    /// A page `rows` tall, viewed `height` rows at a time. The viewport is as
    /// large as a small real selection: the matcher needs some width and
    /// height to tell what scrolls from what doesn't.
    struct Page {
        var width = 360
        var height = 400
        var header = 0
        var footer = 0
        var scrollbar = 10
        var rows = 3000
        /// Page rows drawn blank, like the gaps between paragraphs.
        var blankRows: Set<Int> = []
        /// The footer is translucent: the page shows through it, washed out.
        var translucentFooter = false
        /// Columns at the left that never scroll (a sidebar).
        var sidebar = 0
        /// Every page row drawn as two identical pixel rows, as on Retina.
        var retina = false

        /// The colour of page row `row` at column `x`: distinct for every row,
        /// with text-like variation across it.
        func pageColour(row pixelRow: Int, x: Int) -> (UInt8, UInt8, UInt8) {
            let row = retina ? pixelRow / 2 : pixelRow
            if blankRows.contains(row) { return (250, 250, 250) }
            let seed = UInt32(truncatingIfNeeded: row &* 2654435761) ^ UInt32(truncatingIfNeeded: (x / 5) &* 40503)
            let v = seed ^ (seed >> 13)
            return (UInt8(truncatingIfNeeded: v), UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v >> 16))
        }

        func headerColour(row: Int, x: Int) -> (UInt8, UInt8, UInt8) {
            (30, UInt8(truncatingIfNeeded: 40 + row * 3), UInt8(truncatingIfNeeded: x))
        }

        func footerColour(row: Int, x: Int) -> (UInt8, UInt8, UInt8) {
            (UInt8(truncatingIfNeeded: 200 - row * 2), 60, UInt8(truncatingIfNeeded: 255 - x))
        }

        /// The page seen through a translucent bar: washed out.
        func veiled(_ c: (UInt8, UInt8, UInt8)) -> (UInt8, UInt8, UInt8) {
            (UInt8((Int(c.0) + 3 * 220) / 4), UInt8((Int(c.1) + 3 * 220) / 4), UInt8((Int(c.2) + 3 * 220) / 4))
        }

        func sidebarColour(y: Int, x: Int) -> (UInt8, UInt8, UInt8) {
            (UInt8(truncatingIfNeeded: y * 7 + x), 90, UInt8(truncatingIfNeeded: y * 3))
        }

        /// What the viewport shows when scrolled to `position`.
        func colour(position: Int, y: Int, x: Int) -> (UInt8, UInt8, UInt8) {
            if scrollbar > 0 && x >= width - scrollbar {
                let thumbTop = 10 + position * (height - 60) / max(1, rows)
                return (y >= thumbTop && y < thumbTop + 40) ? (90, 90, 90) : (235, 235, 235)
            }
            if x < sidebar { return sidebarColour(y: y, x: x) }
            if y < header { return headerColour(row: y, x: x) }
            if y >= height - footer {
                return translucentFooter ? veiled(pageColour(row: position + y, x: x))
                                         : footerColour(row: y - (height - footer), x: x)
            }
            return pageColour(row: position + y, x: x)
        }

        /// The stitched page after scrolling as far as `furthest`, without
        /// the scrollbar columns (they differ from strip to strip).
        func expectedRow(_ row: Int, furthest: Int, x: Int) -> (UInt8, UInt8, UInt8) {
            let contentEnd = furthest + height - footer
            if row < header { return headerColour(row: row, x: x) }
            if row < contentEnd { return pageColour(row: row, x: x) }
            // The footer comes from the furthest frame; through a translucent
            // bar that frame shows the page rows just past the content.
            return translucentFooter ? veiled(pageColour(row: row, x: x)) : footerColour(row: row - contentEnd, x: x)
        }

        func image(at position: Int, rowPadding: Int = 0, tweak: ((Int, Int, inout (UInt8, UInt8, UInt8)) -> Void)? = nil) -> CGImage {
            let bytesPerRow = width * 4 + rowPadding
            var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
            for y in 0..<height {
                for x in 0..<width {
                    var c = colour(position: position, y: y, x: x)
                    tweak?(x, y, &c)
                    let o = y * bytesPerRow + x * 4
                    bytes[o] = c.2; bytes[o + 1] = c.1; bytes[o + 2] = c.0; bytes[o + 3] = 255
                }
            }
            let provider = CGDataProvider(data: Data(bytes) as CFData)!
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                           bytesPerRow: bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: ScrollFrameAnalyzer.bitmapInfo, provider: provider,
                           decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        }

        /// The frame as the engine hands it to the stitcher: normalised.
        func frame(at position: Int, rowPadding: Int = 0,
                   tweak: ((Int, Int, inout (UInt8, UInt8, UInt8)) -> Void)? = nil) -> CGImage {
            ScrollFrameAnalyzer.frame(from: image(at: position, rowPadding: rowPadding, tweak: tweak))!.makeImage()!
        }
    }

    private func makeStitcher(_ page: Page, at position: Int = 0, maximumHeight: Int = 100_000,
                              handlesPinnedContent: Bool = true, previewWidth: Int = 40) throws -> ScrollStitcher {
        let configuration = ScrollStitcher.Configuration(
            maximumHeight: maximumHeight, handlesPinnedContent: handlesPinnedContent, previewWidth: previewWidth)
        return try XCTUnwrap(ScrollStitcher(firstFrame: page.frame(at: position), configuration: configuration))
    }

    @discardableResult
    private func feed(_ stitcher: ScrollStitcher, _ page: Page, position: Int, scrollingBack: Bool = false,
                      tweak: ((Int, Int, inout (UInt8, UInt8, UInt8)) -> Void)? = nil) -> ScrollStitcher.Outcome {
        stitcher.process(page.frame(at: position, tweak: tweak), scrollingBack: scrollingBack)
    }

    /// The frame was placed `step` rows further down. How many rows that adds
    /// depends on what came before (small moves accumulate before a strip is
    /// added), so only the final image is checked for those.
    private func assertMoved(_ outcome: ScrollStitcher.Outcome, by step: Int,
                             file: StaticString = #filePath, line: UInt = #line) {
        guard case .scrolled(let shift, _) = outcome else {
            return XCTFail("expected a scroll of \(step), got \(outcome)", file: file, line: line)
        }
        XCTAssertEqual(shift, step, file: file, line: line)
    }

    /// Compares the stitched image with the page, ignoring scrollbar columns.
    private func assertStitched(_ image: CGImage?, _ page: Page, furthest: Int,
                                file: StaticString = #filePath, line: UInt = #line) throws {
        let image = try XCTUnwrap(image, file: file, line: line)
        let expectedHeight = furthest + page.height
        XCTAssertEqual(image.width, page.width, file: file, line: line)
        XCTAssertEqual(image.height, expectedHeight, "stitched height", file: file, line: line)
        guard image.height == expectedHeight else { return }
        let frame = try XCTUnwrap(ScrollFrameAnalyzer.frame(from: image), file: file, line: line)
        var mismatches = 0
        var firstMismatch: Int?
        frame.withPixels { base in
            for row in 0..<image.height {
                for x in stride(from: page.sidebar, to: page.width - page.scrollbar, by: 3) {
                    let expected = page.expectedRow(row, furthest: furthest, x: x)
                    let o = row * frame.bytesPerRow + x * 4
                    if base[o + 2] != expected.0 || base[o + 1] != expected.1 || base[o] != expected.2 {
                        mismatches += 1
                        if firstMismatch == nil { firstMismatch = row }
                        break
                    }
                }
            }
        }
        XCTAssertEqual(mismatches, 0, "rows differ from the page, first at row \(firstMismatch ?? -1)",
                       file: file, line: line)
    }

    // MARK: - Stitching

    func testScrollingDownStitchesThePageExactly() throws {
        var page = Page()
        page.header = 24
        page.footer = 30
        let stitcher = try makeStitcher(page)
        var position = 0
        for step in [37, 120, 5, 150, 90, 1, 63, 170] {
            position += step
            assertMoved(feed(stitcher, page, position: position), by: step)
        }
        XCTAssertLessThanOrEqual(stitcher.scrollingHeight, page.height - 24 - 30,
                                 "the pinned header and footer don't follow the scroll")
        XCTAssertGreaterThanOrEqual(stitcher.scrollingHeight, (page.height - 24 - 30) * 3 / 4,
                                    "Auto Scroll's room: the scrolling part, not just the last step's overlap")
        try assertStitched(stitcher.makeImage(), page, furthest: position)
    }

    func testAPageWithoutPinnedRowsStitchesExactly() throws {
        let page = Page()
        let stitcher = try makeStitcher(page)
        var position = 0
        for step in [60, 60, 200, 13, 99] {
            position += step
            feed(stitcher, page, position: position)
        }
        try assertStitched(stitcher.makeImage(), page, furthest: position)
    }

    func testScrollingBackUpNeverDuplicatesContent() throws {
        var page = Page()
        page.header = 20
        page.footer = 16
        let stitcher = try makeStitcher(page)
        // Down, back up past the start, down again beyond the furthest point.
        // Back up in steps a grab apart sees while the page is moving: a jump
        // back by much of the frame while scrolling down is refused as
        // implausible (look-alike content fakes it).
        for position in [100, 220, 160, 100, 40, 0, 60, 130, 260, 400, 340, 480] {
            let outcome = feed(stitcher, page, position: position)
            if case .scrolled = outcome {} else { XCTFail("position \(position): \(outcome)") }
        }
        try assertStitched(stitcher.makeImage(), page, furthest: 480)
    }

    func testScrollingAboveTheFirstFrameAddsNothing() throws {
        let page = Page()
        let stitcher = try makeStitcher(page, at: 500, previewWidth: 0)
        XCTAssertEqual(stitcher.process(page.frame(at: 420)), .scrolled(shift: -80, appendedRows: 0))
        XCTAssertEqual(stitcher.outputHeight, page.height)
    }

    // MARK: - Taking rows back out by scrolling up

    /// A page with everything pinned that can be.
    private func pinnedPage() -> Page {
        var page = Page()
        page.header = 20
        page.footer = 30
        page.sidebar = 40
        return page
    }

    private func scrollDown(_ stitcher: ScrollStitcher, _ page: Page, to end: Int, from start: Int = 0, step: Int = 220) {
        for position in stride(from: start + step, to: end, by: step) { feed(stitcher, page, position: position) }
        feed(stitcher, page, position: end)
    }

    func testScrollingBackUpEndsTheImageThere() throws {
        for (page, scrollingBack) in [(pinnedPage(), true), (pinnedPage(), false), (Page(), true)] {
            let stitcher = try makeStitcher(page)
            scrollDown(stitcher, page, to: 440)
            for position in [400, 340, 250] {
                feed(stitcher, page, position: position, scrollingBack: scrollingBack)
                XCTAssertEqual(stitcher.outputHeight, page.height + position, "the size follows the page up")
            }
            try assertStitched(stitcher.makeImage(), page, furthest: 250)
        }
    }

    /// The bottom of a translucent bar shows the page behind it: it has to come
    /// from the frame the image ends with, not from the furthest one.
    func testTheHeldBackBottomComesFromTheFrameTheImageEndsWith() throws {
        var page = Page()
        page.footer = 36
        page.translucentFooter = true
        let stitcher = try makeStitcher(page)
        scrollDown(stitcher, page, to: 440)
        for position in [380, 280, 277] { feed(stitcher, page, position: position, scrollingBack: true) }
        try assertStitched(stitcher.makeImage(), page, furthest: 277)
    }

    func testASmallScrollBackIsTakenOutToo() throws {
        // Less than the matcher makes a reference of, whether or not the
        // direction is known.
        for scrollingBack in [true, false] {
            let page = pinnedPage()
            let stitcher = try makeStitcher(page)
            scrollDown(stitcher, page, to: 400)
            feed(stitcher, page, position: 397, scrollingBack: scrollingBack)
            XCTAssertEqual(stitcher.outputHeight, page.height + 397)
            try assertStitched(stitcher.makeImage(), page, furthest: 397)
        }
    }

    /// A flick moves the page by more than a frame between two grabs, so no
    /// two frames in a row overlap.
    func testAFlickBackUpIsFollowed() throws {
        let page = pinnedPage()
        let stitcher = try makeStitcher(page)
        scrollDown(stitcher, page, to: 1100)
        XCTAssertEqual(feed(stitcher, page, position: 650, scrollingBack: true), .scrolled(shift: -450, appendedRows: 0))
        XCTAssertEqual(feed(stitcher, page, position: 130, scrollingBack: true), .scrolled(shift: -520, appendedRows: 0))
        XCTAssertEqual(feed(stitcher, page, position: 130, scrollingBack: true), .unchanged)
        try assertStitched(stitcher.makeImage(), page, furthest: 130)
    }

    /// Going down, such a jump is look-alike content, and stays refused.
    func testAJumpBackIsRefusedWhileScrollingDown() throws {
        let page = Page()
        let stitcher = try makeStitcher(page)
        scrollDown(stitcher, page, to: 660)
        XCTAssertEqual(feed(stitcher, page, position: 100), .lost)
        XCTAssertEqual(stitcher.outputHeight, page.height + 660)
    }

    func testRowsTakenOutComeBackWhenScrollingDownAgain() throws {
        let page = pinnedPage()
        let stitcher = try makeStitcher(page)
        scrollDown(stitcher, page, to: 660)
        feed(stitcher, page, position: 120, scrollingBack: true)
        // Down over known rows, too fast for the matcher, then on past the
        // furthest point, and back a little once more.
        XCTAssertEqual(feed(stitcher, page, position: 600), .scrolled(shift: 480, appendedRows: 0))
        XCTAssertEqual(stitcher.outputHeight, page.height + 600)
        scrollDown(stitcher, page, to: 900, from: 600, step: 150)
        feed(stitcher, page, position: 850, scrollingBack: true)
        try assertStitched(stitcher.makeImage(), page, furthest: 850)
    }

    /// From far up straight past the furthest point: too much for the frame
    /// before, but this one still shows the end of the image.
    func testComingDownPastTheFurthestPointInOneGo() throws {
        let page = pinnedPage()
        let stitcher = try makeStitcher(page)
        scrollDown(stitcher, page, to: 660)
        feed(stitcher, page, position: 120, scrollingBack: true)
        XCTAssertEqual(feed(stitcher, page, position: 790), .scrolled(shift: 670, appendedRows: 130))
        XCTAssertEqual(feed(stitcher, page, position: 1010), .scrolled(shift: 220, appendedRows: 220))
        try assertStitched(stitcher.makeImage(), page, furthest: 1010)
    }

    func testScrollingBackPastTheStartKeepsTheFirstFrame() throws {
        var page = pinnedPage()
        page.scrollbar = 0
        for end in [500, 330] {
            let stitcher = try makeStitcher(page, at: 500)
            scrollDown(stitcher, page, to: 720, from: 500)
            for position in [520, end] { feed(stitcher, page, position: position, scrollingBack: true) }
            XCTAssertEqual(stitcher.outputHeight, page.height)
            let image = try XCTUnwrap(stitcher.makeImage())
            XCTAssertEqual(ScrollFrameAnalyzer.frame(from: image)?.withPixels { Data(bytes: $0, count: page.width * 4 * page.height) },
                           ScrollFrameAnalyzer.frame(from: page.image(at: 500))?.withPixels { Data(bytes: $0, count: page.width * 4 * page.height) },
                           "ending at \(end)")
        }
    }

    /// Lost going down, the page is found again once it is back over rows that
    /// are in the image, wherever that is.
    func testScrollingBackRecoversALostPage() throws {
        let page = pinnedPage()
        let stitcher = try makeStitcher(page)
        scrollDown(stitcher, page, to: 660)
        for position in [1700, 2300] { XCTAssertEqual(feed(stitcher, page, position: position), .lost) }
        XCTAssertTrue(stitcher.isLost)
        feed(stitcher, page, position: 310, scrollingBack: true)
        XCTAssertFalse(stitcher.isLost)
        try assertStitched(stitcher.makeImage(), page, furthest: 310)
    }

    /// Rows that hardly change from one to the next: those beside the right
    /// one fit too, and are not another place.
    func testAFrameOfASmoothPictureIsFoundToTheRow() throws {
        let width = 360, height = 400, rows = 1500
        func picture(_ range: Range<Int>) -> CGImage {
            var bytes = [UInt8](repeating: 255, count: width * 4 * range.count)
            for (index, y) in range.enumerated() {
                for x in 0..<width {
                    let u = Double(x), v = Double(y)
                    let value = 128 + 45 * sin(v / 83 + u / 140) + 40 * sin(v / 131 - u / 60) + 25 * sin(v / 217 + u / 35)
                    for channel in 0..<3 { bytes[(index * width + x) * 4 + channel] = UInt8(max(0, min(255, value))) }
                }
            }
            return CGImage(width: width, height: range.count, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                           space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: ScrollFrameAnalyzer.bitmapInfo,
                           provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false,
                           intent: .defaultIntent)!
        }
        let canvas = ScrollCanvas(width: width, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        XCTAssertTrue(canvas.draw(picture(0..<rows), at: CGRect(x: 0, y: 0, width: width, height: rows)))
        func top(_ position: Int) throws -> Int? {
            let pixels = try XCTUnwrap(ScrollPixels(picture(position..<(position + height))))
            return ScrollPageLocator(frame: pixels, rows: 0..<height, columns: Array(0..<width), in: canvas,
                                     lowest: rows - height / 4)?.top(share: 0.6)
        }
        for position in [0, 313, 700, 1100] { XCTAssertEqual(try top(position), position) }
        XCTAssertEqual(try top(1290), 1290, "past the end, by the rows above it")
        XCTAssertNil(try top(1395), "too little of it is in the image")
        XCTAssertNil(try top(3000), "not in the image at all")
    }

    func testARowPatternThatRepeatsIsNotGuessedAt() throws {
        // Every 200 rows look the same: a frame fits in several places.
        let page = Page()
        func frame(_ position: Int) -> CGImage { page.frame(at: position % 200) }
        let canvas = ScrollCanvas(width: page.width, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        for index in 0..<8 {
            let half = try XCTUnwrap(frame(0).cropping(to: CGRect(x: 0, y: 0, width: page.width, height: 200)))
            XCTAssertTrue(canvas.draw(half, at: CGRect(x: 0, y: index * 200, width: page.width, height: 200)))
        }
        let piece = try XCTUnwrap(ScrollPixels(frame(0)))
        let columns = Array(0..<(page.width - page.scrollbar))
        func locator(lowest: Int) -> ScrollPageLocator? {
            ScrollPageLocator(frame: piece, rows: 0..<180, columns: columns, in: canvas, lowest: lowest)
        }
        XCTAssertNil(try XCTUnwrap(locator(lowest: 1200)).top(share: 0.6))
        XCTAssertEqual(try XCTUnwrap(locator(lowest: 100)).top(share: 0.6), 0, "one place left")
    }

    /// Where no single place fits, a short step the image agrees with does.
    func testShortStepsBackOverARepeatingPatternAreFollowed() throws {
        let page = Page()
        func feed(_ stitcher: ScrollStitcher, _ position: Int, back: Bool) {
            // Every 230 rows look the same.
            var blank = page
            blank.rows = 3000
            let image = blank.image(at: 0) { x, y, colour in
                if x < page.width - page.scrollbar { colour = page.pageColour(row: (position + y) % 230, x: x) }
            }
            stitcher.process(ScrollFrameAnalyzer.frame(from: image)!.makeImage()!, scrollingBack: back)
        }
        let first = page.image(at: 0) { x, y, colour in
            if x < page.width - page.scrollbar { colour = page.pageColour(row: y % 230, x: x) }
        }
        let stitcher = try XCTUnwrap(ScrollStitcher(firstFrame: ScrollFrameAnalyzer.frame(from: first)!.makeImage()!,
                                                    configuration: .init(maximumHeight: 100_000, handlesPinnedContent: true, previewWidth: 0)))
        for position in stride(from: 50, through: 500, by: 50) { feed(stitcher, position, back: false) }
        XCTAssertEqual(stitcher.outputHeight, page.height + 500)
        for position in [460, 410, 360] {
            feed(stitcher, position, back: true)
            XCTAssertEqual(stitcher.outputHeight, page.height + position)
        }
    }

    func testAFrameThatCantBePlacedIsSetAsideUntilTrackingResumes() throws {
        var page = Page()
        page.footer = 20
        let stitcher = try makeStitcher(page)
        feed(stitcher, page, position: 100)
        // Further than a screen in one go: no overlap with the last frame.
        XCTAssertEqual(feed(stitcher, page, position: 100 + page.height + 40), .lost)
        XCTAssertFalse(stitcher.isLost, "one unmatched frame may be a transient")
        XCTAssertEqual(feed(stitcher, page, position: 100 + page.height + 90), .lost)
        XCTAssertTrue(stitcher.isLost)
        XCTAssertEqual(stitcher.outputHeight, 100 + page.height, "nothing may be glued on across the gap")
        // Scrolling back to where the last placed frame overlaps carries on.
        XCTAssertEqual(feed(stitcher, page, position: 180), .scrolled(shift: 80, appendedRows: 80))
        XCTAssertFalse(stitcher.isLost)
        feed(stitcher, page, position: 300)
        try assertStitched(stitcher.makeImage(), page, furthest: 300)
    }

    func testRetinaLinesStitchWithoutSeams() throws {
        // Found on a real capture: with every line two identical pixel rows,
        // seams came out a pixel row off.
        var page = Page()
        page.retina = true
        page.header = 20
        page.footer = 24
        let stitcher = try makeStitcher(page)
        var position = 0
        for step in [57, 28, 84, 1, 112, 33] {
            position += step
            assertMoved(feed(stitcher, page, position: position), by: step)
        }
        try assertStitched(stitcher.makeImage(), page, furthest: position)
    }

    func testATranslucentFooterIsKeptOutOfTheStrips() throws {
        var page = Page()
        page.footer = 36
        page.translucentFooter = true
        let stitcher = try makeStitcher(page)
        var position = 0
        for step in [70, 45, 120] {
            position += step
            feed(stitcher, page, position: position)
        }
        try assertStitched(stitcher.makeImage(), page, furthest: position)
    }

    func testASlowStartAccumulatesAndStitchesExactly() throws {
        // A pixel or two per grab: small moves gather against the same frame
        // until one strip is worth adding, and each still reports its own move.
        var page = Page()
        page.footer = 30
        let stitcher = try makeStitcher(page)
        var position = 0
        for step in [1, 1, 2, 3, 5] {
            position += step
            XCTAssertEqual(feed(stitcher, page, position: position), .scrolled(shift: step, appendedRows: 0),
                           "too little to add a strip yet")
        }
        position += 8
        XCTAssertEqual(feed(stitcher, page, position: position), .scrolled(shift: 8, appendedRows: 20),
                       "together the small moves are worth a strip")
        position += 40
        assertMoved(feed(stitcher, page, position: position), by: 40)
        position += 75
        feed(stitcher, page, position: position)
        try assertStitched(stitcher.makeImage(), page, furthest: position)
    }

    func testASmallFinalScrollStillReachesTheImage() throws {
        // Too little to append on its own, but the capture ends there.
        var page = Page()
        page.footer = 20
        let stitcher = try makeStitcher(page)
        feed(stitcher, page, position: 120)
        feed(stitcher, page, position: 123)
        feed(stitcher, page, position: 125)
        try assertStitched(stitcher.makeImage(), page, furthest: 125)
    }

    func testASidebarInTheSelectionDoesNotBreakStitching() throws {
        var page = Page()
        page.sidebar = 30
        page.footer = 16
        let stitcher = try makeStitcher(page)
        var position = 0
        for step in [64, 9, 140, 77] {
            position += step
            assertMoved(feed(stitcher, page, position: position), by: step)
        }
        try assertStitched(stitcher.makeImage(), page, furthest: position)
    }

    func testAnUnmovedFrameChangesNothing() throws {
        let page = Page()
        let stitcher = try makeStitcher(page)
        XCTAssertEqual(feed(stitcher, page, position: 0), .unchanged)
        XCTAssertEqual(stitcher.outputHeight, page.height)
        try assertStitched(stitcher.makeImage(), page, furthest: 0)
    }

    func testABlinkingCaretDoesNotCountAsMovement() throws {
        let page = Page()
        let stitcher = try makeStitcher(page)
        let caret: (Int, Int, inout (UInt8, UInt8, UInt8)) -> Void = { x, y, c in
            if x >= 50 && x < 52 && y >= 100 && y < 120 { c = (0, 0, 0) }
        }
        XCTAssertEqual(feed(stitcher, page, position: 0, tweak: caret), .unchanged)
    }

    func testAnAnimatedBlockDoesNotStopAlignment() throws {
        var page = Page()
        page.height = 400
        let stitcher = try makeStitcher(page)
        var position = 0
        for (index, step) in [40, 70, 55, 160].enumerated() {
            position += step
            // A spinner pinned to the same spot of the screen, in a new state each frame.
            let spinner: (Int, Int, inout (UInt8, UInt8, UInt8)) -> Void = { x, y, c in
                if x >= 20 && x < 44 && y >= 150 && y < 174 { c = (UInt8(index * 60), 0, 255) }
            }
            assertMoved(feed(stitcher, page, position: position, tweak: spinner), by: step)
        }
    }

    func testBlankStretchesStillStitchExactly() throws {
        var page = Page()
        page.blankRows = Set(300..<420).union(600..<640)
        page.footer = 12
        let stitcher = try makeStitcher(page)
        var position = 0
        for step in [80, 80, 80, 80, 80, 80, 80, 80] {
            position += step
            XCTAssertNotEqual(feed(stitcher, page, position: position), .lost, "position \(position)")
        }
        try assertStitched(stitcher.makeImage(), page, furthest: position)
    }

    func testThePageStopsAtTheHeightLimit() throws {
        let page = Page()
        let limit = page.height + 150
        let stitcher = try makeStitcher(page, maximumHeight: limit)
        XCTAssertEqual(feed(stitcher, page, position: 100), .scrolled(shift: 100, appendedRows: 100))
        XCTAssertEqual(feed(stitcher, page, position: 200), .limitReached)
        XCTAssertEqual(feed(stitcher, page, position: 210), .limitReached, "a full page takes nothing more")
        try assertStitched(stitcher.makeImage(), page, furthest: 100)
    }

    /// The held-back bottom is drawn at the end from the last frame placed.
    /// The frame that didn't fit under the limit is a step further down:
    /// its bottom glued to the image skipped that step (Wikipedia, 146 rows
    /// lost just above the end).
    func testTheBottomAtTheLimitComesFromTheLastFramePlaced() throws {
        var page = Page()
        page.footer = 36
        page.translucentFooter = true
        let stitcher = try makeStitcher(page, maximumHeight: page.height + 150)
        XCTAssertEqual(feed(stitcher, page, position: 100), .scrolled(shift: 100, appendedRows: 100))
        XCTAssertEqual(feed(stitcher, page, position: 200), .limitReached)
        try assertStitched(stitcher.makeImage(), page, furthest: 100)
    }

    func testTheFirstFrameIsKeptWholeEvenAboveTheLimit() throws {
        let page = Page()
        let stitcher = try makeStitcher(page, maximumHeight: 50)
        XCTAssertEqual(feed(stitcher, page, position: 90), .limitReached)
        try assertStitched(stitcher.makeImage(), page, furthest: 0)
    }

    func testPinnedContentHandlingCanBeTurnedOff() throws {
        var page = Page()
        page.footer = 20
        let stitcher = try makeStitcher(page, handlesPinnedContent: false)
        XCTAssertEqual(feed(stitcher, page, position: 90), .scrolled(shift: 90, appendedRows: 90),
                       "every row of the frame is stitched as captured, footer included")
        XCTAssertEqual(try XCTUnwrap(stitcher.makeImage()).height, page.height + 90)
    }

    func testFramesOfAnotherSizeAreRejected() throws {
        let page = Page()
        let stitcher = try makeStitcher(page)
        var other = page
        other.height = 200
        XCTAssertEqual(stitcher.process(other.frame(at: 10)), .rejected)
        XCTAssertEqual(stitcher.outputHeight, page.height)
    }

    func testPaddedRowsStitchLikeTightOnes() throws {
        var page = Page()
        page.footer = 18
        let configuration = ScrollStitcher.Configuration(maximumHeight: 100_000, handlesPinnedContent: true, previewWidth: 0)
        let first = page.frame(at: 0, rowPadding: 52)
        XCTAssertEqual(first.bytesPerRow, page.width * 4 + 52, "already-native frames keep their stride")
        let stitcher = try XCTUnwrap(ScrollStitcher(firstFrame: first, configuration: configuration))
        for position in [70, 140, 260] {
            let step = position == 260 ? 120 : 70
            assertMoved(stitcher.process(page.frame(at: position, rowPadding: 52)), by: step)
        }
        try assertStitched(stitcher.makeImage(), page, furthest: 260)
    }

    // MARK: - Preview

    func testThePreviewFollowsTheStitchedPage() throws {
        var page = Page()
        page.footer = 20
        let stitcher = try makeStitcher(page, previewWidth: 40)
        var position = 0
        for step in [100, 100, 100] {
            position += step
            feed(stitcher, page, position: position)
        }
        let preview = try XCTUnwrap(stitcher.makePreviewImage())
        XCTAssertEqual(preview.width, 40)
        let expected = Double(stitcher.outputHeight) * 40 / Double(page.width)
        XCTAssertEqual(Double(preview.height), expected, accuracy: 2)
    }

    func testThePreviewShrinksAndGrowsWithThePage() throws {
        var page = Page()
        page.footer = 20
        let stitcher = try makeStitcher(page, previewWidth: 40)
        scrollDown(stitcher, page, to: 440)
        let full = try XCTUnwrap(stitcher.makePreviewImage()).height
        feed(stitcher, page, position: 60, scrollingBack: true)
        let shorter = try XCTUnwrap(stitcher.makePreviewImage())
        XCTAssertEqual(Double(shorter.height), Double(page.height + 60) * 40 / Double(page.width), accuracy: 2)
        scrollDown(stitcher, page, to: 440, from: 60, step: 190)
        XCTAssertEqual(try XCTUnwrap(stitcher.makePreviewImage()).height, full)
    }

    // MARK: - Engine

    func testTheEngineStitchesFromRawGrabs() async throws {
        var page = Page()
        page.header = 16
        page.footer = 24
        let engine = ScrollCaptureEngine(heightPreference: 0, handlesPinnedContent: true,
                                         scrollbarAllowance: 12, previewWidth: 40)
        _ = await engine.ingest(page.image(at: 0), stitch: false)
        let second = await engine.ingest(page.image(at: 0), stitch: false)
        XCTAssertTrue(second.isSettled, "two identical grabs mean the page is at rest")
        let begun = await engine.beginWithLatest()
        XCTAssertNotNil(begun?.preview)
        var position = 0
        for step in [90, 45, 160] {
            position += step
            let report = await engine.ingest(page.image(at: position), stitch: true)
            assertMoved(try XCTUnwrap(report.outcome), by: step)
            XCTAssertFalse(report.isSettled)
        }
        let image = await engine.finish()
        try assertStitched(image, page, furthest: position)
        let afterFinish = await engine.finish()
        XCTAssertNil(afterFinish, "a finished engine has nothing more to give")
    }

    func testTheEngineReportsTheSizeThePageWasLeftAt() async throws {
        let page = pinnedPage()
        let engine = ScrollCaptureEngine(heightPreference: 0, handlesPinnedContent: true,
                                         scrollbarAllowance: 12, previewWidth: 40)
        _ = await engine.ingest(page.image(at: 0), stitch: false)
        _ = await engine.beginWithLatest()
        for position in [180, 360, 540] { _ = await engine.ingest(page.image(at: position), stitch: true) }
        let back = await engine.ingest(page.image(at: 90), stitch: true, scrollingBack: true)
        XCTAssertEqual(back.outputPixelSize, CGSize(width: page.width, height: page.height + 90))
        XCTAssertFalse(back.isLost)
        let image = await engine.finish()
        try assertStitched(image, page, furthest: 90)
    }

    func testTheEngineLeavesThePageAloneWhenTheLastLookShowsSomethingElse() async throws {
        let page = Page()
        let engine = ScrollCaptureEngine(heightPreference: 0, handlesPinnedContent: true, scrollbarAllowance: 10, previewWidth: 0)
        _ = await engine.ingest(page.image(at: 0), stitch: false)
        _ = await engine.beginWithLatest()
        for position in [120, 240] { _ = await engine.ingest(page.image(at: position), stitch: true) }
        let elsewhere = await engine.ingest(page.image(at: 1900), stitch: true, onlyIfRecognised: true)
        XCTAssertEqual(elsewhere.outcome, .lost)
        XCTAssertFalse(elsewhere.isLost)
        XCTAssertEqual(elsewhere.outputPixelSize.height, CGFloat(page.height + 240))
        let back = await engine.ingest(page.image(at: 60), stitch: true, onlyIfRecognised: true)
        XCTAssertEqual(back.outputPixelSize.height, CGFloat(page.height + 60))
    }

    func testADiscardedEngineIgnoresEverything() async throws {
        let page = Page()
        let engine = ScrollCaptureEngine(heightPreference: 0, handlesPinnedContent: true,
                                         scrollbarAllowance: 12, previewWidth: 0)
        _ = await engine.ingest(page.image(at: 0), stitch: false)
        _ = await engine.beginWithLatest()
        engine.discard()
        let report = await engine.ingest(page.image(at: 50), stitch: true)
        XCTAssertNil(report.outcome)
        let image = await engine.finish()
        XCTAssertNil(image)
    }

    func testHeightLimitHonoursThePreferenceWithinHardCeilings() {
        XCTAssertEqual(ScrollCaptureEngine.heightLimit(preference: 30_000, width: 2000), 30_000)
        XCTAssertEqual(ScrollCaptureEngine.heightLimit(preference: 0, width: 100), ScrollCaptureEngine.maximumRows)
        XCTAssertEqual(ScrollCaptureEngine.heightLimit(preference: 0, width: 6000),
                       ScrollCaptureEngine.maximumBytes / (6000 * 4), "unlimited still stops at 1 GiB")
        XCTAssertEqual(ScrollCaptureEngine.heightLimit(preference: 500_000, width: 100), ScrollCaptureEngine.maximumRows)
    }
}
