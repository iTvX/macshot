import CoreGraphics
import XCTest

/// End to end without a screen: frames of a synthetic page at a sequence of
/// scroll positions go through `ScrollStitcher`, and the result is compared
/// pixel for pixel with the page rendered in one piece. Elements that don't
/// scroll must appear exactly once. Ported from upstream macshot with the
/// stitcher it covers.
@MainActor
final class ScrollStitcherPageTests: XCTestCase {

    private let width = 360, height = 300

    private func makeStitcher(_ firstFrame: CGImage, handlesPinnedContent: Bool = true) -> ScrollStitcher {
        ScrollStitcher(firstFrame: firstFrame, configuration: .init(
            maximumHeight: 100_000, handlesPinnedContent: handlesPinnedContent, previewWidth: 0))!
    }

    /// Page rows drawn into a context whose top-left is page row `scroll`.
    private func drawPage(_ context: CGContext, scroll: Int, height: Int, columns: Range<Int>? = nil) {
        let area = columns ?? 0..<width
        let rowHeight = 22
        for row in max(0, scroll / rowHeight - 1)...((scroll + height) / rowHeight + 1) {
            var seed = UInt64(row) &* 6364136223846793005 &+ 1442695040888963407
            func next() -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) }
            let y = row * rowHeight - scroll
            var x = area.lowerBound + 10 + next() % 18
            while x < area.upperBound - 24 {
                let w = 8 + next() % 36
                context.setFillColor(CGColor(gray: CGFloat(next() % 70) / 255, alpha: 1))
                context.fill(CGRect(x: x, y: y + 5, width: min(w, area.upperBound - 10 - x), height: 10))
                x += w + 5 + next() % 9
            }
        }
    }

    private func image(height: Int, _ draw: (CGContext) -> Void) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        draw(context)
        return context.makeImage()!
    }

    private func stitch(_ positions: [Int], handlesPinnedContent: Bool = true,
                        frame: @escaping (CGContext, Int) -> Void) -> CGImage {
        let stitcher = makeStitcher(image(height: height) { frame($0, positions[0]) },
                                      handlesPinnedContent: handlesPinnedContent)
        for position in positions.dropFirst() {
            stitcher.process(image(height: height) { frame($0, position) })
        }
        return stitcher.makeImage()!
    }

    /// Bytes of rows `rows` and columns `columns`, for exact comparison.
    private func pixels(_ image: CGImage, rows: Range<Int>, columns: Range<Int>? = nil) -> [UInt8] {
        let frame = ScrollPixels(image)!
        let span = columns ?? 0..<image.width
        var out: [UInt8] = []
        for y in rows { for x in span { let o = frame.offset(x: x, y: y)!; out += [frame.bytes[o], frame.bytes[o + 1], frame.bytes[o + 2]] } }
        return out
    }


    /// Exact comparison that reports where images differ instead of dumping pixels.
    private func assertSameRows(_ a: CGImage, _ b: CGImage, rows: Range<Int>, columns: Range<Int>? = nil,
                                file: StaticString = #filePath, line: UInt = #line) {
        var differing: [Int] = []
        for row in rows where pixels(a, rows: row..<(row + 1), columns: columns) != pixels(b, rows: row..<(row + 1), columns: columns) {
            differing.append(row)
        }
        XCTAssertTrue(differing.isEmpty, "\(differing.count) rows differ, first at \(differing.first ?? -1), last at \(differing.last ?? -1)",
                      file: file, line: line)
    }

    private let positions = [0, 37, 90, 151, 230, 300, 372]

    func testPlainPageStitchesPixelExact() {
        let stitched = stitch(positions) { self.drawPage($0, scroll: $1, height: self.height) }
        let total = height + positions.last!
        XCTAssertEqual(stitched.height, total)
        let expected = image(height: total) { self.drawPage($0, scroll: 0, height: total) }
        assertSameRows(stitched, expected, rows: 0..<total)
    }

    /// Scrolling back up and down again must not add those rows twice.
    func testScrollingBackUpAddsNothingTwice() {
        let path = [0, 80, 160, 100, 40, 120, 200, 280]
        let stitched = stitch(path) { self.drawPage($0, scroll: $1, height: self.height) }
        let total = height + 280
        XCTAssertEqual(stitched.height, total)
        let expected = image(height: total) { self.drawPage($0, scroll: 0, height: total) }
        assertSameRows(stitched, expected, rows: 0..<total)
    }

    /// The page left above the furthest point reached: the image is the page
    /// up to there, as if it had never gone further.
    func testScrollingBackUpGivesTheImageOfTheShorterCapture() {
        func frame(_ context: CGContext, _ scroll: Int) {
            drawPage(context, scroll: scroll, height: height, columns: 90..<360)
            drawPage(context, scroll: 0, height: height, columns: 0..<80)
            context.setFillColor(CGColor(red: 0.2, green: 0.3, blue: 0.9, alpha: 1))
            context.fill(CGRect(x: 0, y: height - 34, width: width, height: 34))
        }
        for path in [[230, 151, 151], [300, 240, 190, 151]] {
            let stitcher = makeStitcher(image(height: height) { frame($0, 0) })
            for position in positions.dropFirst() { stitcher.process(image(height: height) { frame($0, position) }) }
            for position in path { stitcher.process(image(height: height) { frame($0, position) }, scrollingBack: true) }
            let short = stitch([0, 37, 90, 151], frame: frame)
            let image = stitcher.makeImage()!
            XCTAssertEqual(image.height, short.height)
            assertSameRows(image, short, rows: 0..<min(image.height, short.height))
        }
    }

    /// A video filling a third of the frame looks different every time. The rows
    /// around it still say where the page is, up and down.
    func testScrollingBackPastAPlayingVideoIsFollowed() {
        var tick = 0
        func frame(_ position: Int) -> CGImage {
            tick += 1
            return image(height: height) { context in
                drawPage(context, scroll: position, height: height)
                for row in 0..<10 {
                    for column in 0..<24 {
                        let shade = CGFloat((row * 37 + column * 61 + tick * 83) % 200) / 255
                        context.setFillColor(CGColor(red: shade, green: 1 - shade, blue: 0.5, alpha: 1))
                        context.fill(CGRect(x: 30 + column * 12, y: 330 + row * 10 - position, width: 12, height: 10))
                    }
                }
            }
        }
        let stitcher = makeStitcher(frame(0))
        for position in stride(from: 50, through: 350, by: 50) { stitcher.process(frame(position)) }
        XCTAssertEqual(stitcher.outputHeight, height + 350)
        for (positions, back) in [([300, 230, 170], true), ([210, 280, 350, 400], false)] {
            for position in positions {
                stitcher.process(frame(position), scrollingBack: back)
                XCTAssertEqual(stitcher.outputHeight, height + position)
            }
        }
    }

    // MARK: - Look-alike rows

    /// A list whose entries all have the same icon, label and rule; only the
    /// words tell them apart. Frame pairs that share nothing still line up.
    private func drawList(_ context: CGContext, scroll: Int, height: Int) {
        let entry = 44
        for row in max(0, scroll / entry - 1)...((scroll + height) / entry + 1) {
            var seed = UInt64(row) &* 6364136223846793005 &+ 1442695040888963407
            func next() -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) }
            let y = row * entry - scroll
            context.setFillColor(CGColor(gray: 0.35, alpha: 1))
            context.fill(CGRect(x: 14, y: y + 8, width: 26, height: 26))
            context.fill(CGRect(x: 52, y: y + 8, width: 120, height: 9))
            context.setFillColor(CGColor(gray: 0.8, alpha: 1))
            context.fill(CGRect(x: 10, y: y + 42, width: 330, height: 1))
            context.setFillColor(CGColor(gray: 0.45, alpha: 1))
            var x = 52
            while x < 300 {
                let w = 8 + next() % 30
                context.fill(CGRect(x: x, y: y + 23, width: min(w, 330 - x), height: 9))
                x += w + 6 + next() % 8
            }
        }
    }

    private func listFrame(_ scroll: Int) -> CGImage { image(height: height) { drawList($0, scroll: scroll, height: height) } }

    /// The list scrolled down to `end` in steps of 60.
    private func listScrolled(to end: Int) -> ScrollStitcher {
        let stitcher = makeStitcher(listFrame(0))
        for position in Array(stride(from: 60, to: end, by: 60)) + [end] { stitcher.process(listFrame(position)) }
        return stitcher
    }

    private func assertList(_ stitcher: ScrollStitcher, endsAt end: Int, file: StaticString = #filePath, line: UInt = #line) {
        let image = stitcher.makeImage()!, total = height + end
        XCTAssertEqual(image.height, total, file: file, line: line)
        assertSameRows(image, self.image(height: total) { drawList($0, scroll: 0, height: total) }, rows: 0..<min(image.height, total),
                       file: file, line: line)
    }

    /// Evenly spaced lines of small characters, as in a listing. `label` is
    /// what every line begins with; the rest differs from line to line.
    private func drawListing(_ context: CGContext, scroll: Int, height: Int, pitch: Int, label: Int = 0) {
        context.setFillColor(CGColor(gray: 0.15, alpha: 1))
        for row in max(0, scroll / pitch - 1)...((scroll + height) / pitch + 1) {
            var seed: UInt64 = 0
            func next() -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) }
            func start(_ value: Int) { seed = UInt64(value + 1) &* 6364136223846793005 &+ 1442695040888963407 }
            func character(_ index: Int) {
                let shape = next()
                for cell in 0..<12 where shape >> cell & 1 == 1 {
                    context.fill(CGRect(x: 10 + index * 8 + cell % 3 * 2, y: row * pitch - scroll + 3 + cell / 3 * 2, width: 2, height: 2))
                }
            }
            start(-1)
            for index in 0..<label { character(index) }
            start(row)
            for index in label..<(label + 4 + next() % (38 - label)) { character(index) }
        }
    }

    /// Entries of a list that are the same but for the number in them.
    private func drawEntries(_ context: CGContext, scroll: Int, height: Int) {
        let entry = 96
        for row in max(0, scroll / entry - 1)...((scroll + height) / entry + 1) {
            let y = row * entry - scroll
            context.setFillColor(CGColor(gray: 0.4, alpha: 1))
            context.fill(CGRect(x: 12, y: y + 10, width: 60, height: 60))
            context.setFillColor(CGColor(gray: 0.15, alpha: 1))
            for (line, widths) in [[40, 22, 61, 34], [70, 31, 18, 52], [25, 48, 39]].enumerated() {
                var x = 140
                for width in widths { context.fill(CGRect(x: x, y: y + 12 + line * 22, width: width, height: 10)); x += width + 7 }
            }
            var seed = UInt64(row) &* 6364136223846793005 &+ 1442695040888963407
            for digit in 0..<3 {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                for cell in 0..<15 where seed >> (40 + cell) & 1 == 1 {
                    context.fill(CGRect(x: 88 + digit * 12 + cell % 3 * 3, y: y + 12 + cell / 3 * 3, width: 3, height: 3))
                }
            }
        }
    }

    /// The page scrolled through `positions`, compared with the page in one piece.
    private func assertStitches(_ positions: [Int], _ name: String, file: StaticString = #filePath, line: UInt = #line,
                                draw: @escaping (CGContext, Int, Int) -> Void) {
        let total = height + positions.max()!
        let result = stitch(positions) { draw($0, $1, self.height) }, page = image(height: total) { draw($0, 0, total) }
        XCTAssertEqual(result.height, total, name, file: file, line: line)
        XCTAssertTrue(result.height == total && pixels(result, rows: 0..<total) == pixels(page, rows: 0..<total),
                      "\(name): rows are wrong", file: file, line: line)
    }

    /// The matcher first looks at rows averaged in fours. Lines this evenly
    /// spaced average into something else unless the step is a multiple of
    /// four, and then a wrong place looked best.
    func testEvenlySpacedLinesAreFollowedAtAnyStep() {
        for (pitch, label, step) in [(13, 12, 77), (14, 20, 133), (17, 0, 171), (17, 12, 90), (18, 20, 119), (19, 12, 41), (21, 12, 90)] {
            assertStitches([0, step, 2 * step], "lines \(pitch) apart, step \(step)") {
                self.drawListing($0, scroll: $1, height: $2, pitch: pitch, label: label)
            }
        }
    }

    /// Only the number says which entry it is, so every entry fits in several
    /// places nearly as well.
    func testEntriesThatDifferByANumberAreFollowed() {
        for step in [96, 133, 171] {
            assertStitches([0, 40, 40 + step, 40 + 2 * step, 70 + 2 * step], "step \(step)") {
                self.drawEntries($0, scroll: $1, height: $2)
            }
        }
    }

    /// Page Down, Home or a click on a link while the capture runs, which no
    /// wheel told of: the screen shares little or nothing with the image. That
    /// has to be said, not covered up with content that looks alike, and once
    /// the page is back the capture goes on.
    func testAPageThatJumpsIsNotJoinedToLookAlikeContent() {
        let pages: [(String, (CGContext, Int, Int) -> Void)] = [
            ("list", { self.drawList($0, scroll: $1, height: $2) }),
            ("entries", { self.drawEntries($0, scroll: $1, height: $2) }),
            ("lines", { self.drawListing($0, scroll: $1, height: $2, pitch: 17, label: 12) }),
        ]
        for (name, draw) in pages {
            func frame(_ scroll: Int) -> CGImage { image(height: height) { draw($0, scroll, height) } }
            for (end, jumps) in [(127, [290, 440]), (321, [-261, 300])] {
                for jump in jumps {
                    let stitcher = makeStitcher(frame(0))
                    for position in Array(stride(from: 90, to: end, by: 90)) + [end] { stitcher.process(frame(position)) }
                    XCTAssertEqual(stitcher.process(frame(end + jump)), .lost, "\(name) at \(end), jump \(jump)")
                    stitcher.process(frame(end + 50))
                    let image = stitcher.makeImage()!, total = height + end + 50
                    XCTAssertTrue(image.height == total && pixels(image, rows: 0..<total)
                                  == pixels(self.image(height: total) { draw($0, 0, total) }, rows: 0..<total),
                                  "\(name) at \(end), jump \(jump): the image is spoiled")
                }
            }
        }
    }

    /// Too fast down such a list, then back up: a few rows that every entry has
    /// say nothing about which entry the screen shows.
    func testALostListIsFoundAgainOnlyWhereTheNumbersFit() {
        func frame(_ scroll: Int) -> CGImage { image(height: height) { drawEntries($0, scroll: scroll, height: height) } }
        let end = 189
        let stitcher = makeStitcher(frame(0))
        for position in [90, end] { stitcher.process(frame(position)) }
        for step in [810, 1010] { XCTAssertEqual(stitcher.process(frame(end + step)), .lost) }
        for step in [860, 650, 450, 330] {
            XCTAssertEqual(stitcher.process(frame(end + step), scrollingBack: true), .lost, "\(step) further down from \(end)")
        }
        stitcher.process(frame(end + 60), scrollingBack: true)
        stitcher.process(frame(end + 130))
        let result = stitcher.makeImage()!, total = height + end + 130
        XCTAssertEqual(result.height, total)
        assertSameRows(result, image(height: total) { drawEntries($0, scroll: 0, height: total) }, rows: 0..<min(result.height, total))
    }

    /// A browser shows what scrolled into view before it has drawn it: the lower
    /// end of the frame is still background, through the middle of a line.
    func testRowsDrawnAFrameLateAreNotMissing() {
        // A bullet at some lines, in columns that are blank otherwise.
        func draw(_ context: CGContext, scroll: Int, height: Int) {
            drawPage(context, scroll: scroll, height: height, columns: 40..<width)
            context.setFillColor(CGColor(gray: 0.1, alpha: 1))
            for row in [3, 11, 16, 20] { context.fill(CGRect(x: 20, y: row * 22 + 7 - scroll, width: 6, height: 6)) }
        }
        func frame(_ scroll: Int, missing: Int = 0) -> CGImage {
            image(height: height) { context in
                draw(context, scroll: scroll, height: height)
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.fill(CGRect(x: 0, y: height - missing, width: width, height: missing))
            }
        }
        func assertPage(_ frames: [CGImage], endsAt end: Int, _ name: String, line: UInt = #line) {
            let stitcher = makeStitcher(frames[0])
            for frame in frames.dropFirst() { stitcher.process(frame) }
            let result = stitcher.makeImage()!, total = height + end
            XCTAssertEqual(result.height, total, name, line: line)
            assertSameRows(result, image(height: total) { draw($0, scroll: 0, height: total) }, rows: 0..<min(result.height, total), line: line)
        }
        assertPage([frame(0), frame(90, missing: 52), frame(170), frame(230)], endsAt: 230, "drawn in the next frame")
        assertPage([frame(0), frame(90, missing: 70), frame(150, missing: 130), frame(200)], endsAt: 200, "two frames late")
        assertPage([frame(0), frame(90), frame(170, missing: 61), frame(170)], endsAt: 170, "drawn once the page rests")
    }

    /// Something that floats over the page where a strip ended in a gap between
    /// two lines isn't the page drawn late.
    func testABoxOverABlankIsNotTakenForLateRows() {
        func frame(_ scroll: Int, box: Bool = false) -> CGImage {
            image(height: height) { context in
                context.saveGState()
                // Lines only above and below a gap of 60 rows.
                context.clip(to: [CGRect(x: 0, y: -scroll, width: width, height: 340), CGRect(x: 0, y: 400 - scroll, width: width, height: 900)])
                drawPage(context, scroll: scroll, height: height)
                context.restoreGState()
                guard box else { return }
                context.setFillColor(CGColor(gray: 0.3, alpha: 1))
                context.fill(CGRect(x: 40, y: 300 - scroll, width: 200, height: 90))
            }
        }
        let stitcher = makeStitcher(frame(0))
        for next in [frame(90), frame(150, box: true), frame(210)] { stitcher.process(next) }
        let result = stitcher.makeImage()!
        XCTAssertEqual(result.height, height + 210)
        XCTAssertEqual(pixels(result, rows: 345..<390), pixels(image(height: height) { _ in }, rows: 0..<45), "the gap stays empty")
    }

    /// Page Down just before Stop: the screen shares next to nothing with the
    /// image, which has to stay as it was rather than take rows from elsewhere.
    func testTheLastLookNeverAddsLookAlikeRows() {
        for (end, screen) in [(420, 710), (441, 731)] {
            let stitcher = listScrolled(to: end)
            stitcher.process(listFrame(screen), onlyIfRecognised: true)
            assertList(stitcher, endsAt: end)
        }
        // Another page altogether, as after changing tabs.
        let stitcher = listScrolled(to: 420)
        XCTAssertEqual(stitcher.process(image(height: height) { drawPage($0, scroll: 90, height: height) }, onlyIfRecognised: true), .lost)
        assertList(stitcher, endsAt: 420)
    }

    /// Page Up, or a few presses of an arrow key, before Stop: the image ends
    /// where the screen is, although no wheel said so.
    func testTheLastLookFollowsAPageMovedByAKey() {
        for (end, screen) in [(427, 177), (420, 0), (420, 480)] {
            let stitcher = listScrolled(to: end)
            stitcher.process(listFrame(screen), onlyIfRecognised: true)
            assertList(stitcher, endsAt: screen)
        }
    }

    /// A header that shows once the page is scrolled (Wikipedia's) covers rows
    /// the image has without it.
    func testTheLastLookFollowsAPageWhoseHeaderShowsLater() {
        func frame(_ scroll: Int) -> CGImage {
            image(height: height) { context in
                drawList(context, scroll: scroll, height: height)
                guard scroll > 80 else { return }
                context.setFillColor(CGColor(gray: 0.95, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: width, height: 36))
                context.setFillColor(CGColor(gray: 0.1, alpha: 1))
                for x in stride(from: 12, to: 300, by: 37) { context.fill(CGRect(x: x, y: 12, width: 21, height: 12)) }
            }
        }
        for (screen, end) in [(300, 300), (730, 420)] {
            let stitcher = makeStitcher(frame(0))
            for position in stride(from: 60, through: 420, by: 60) { stitcher.process(frame(position)) }
            stitcher.process(frame(screen), onlyIfRecognised: true)
            assertList(stitcher, endsAt: end)
        }
    }

    func testTheLastLookBeforeAnyScrollingKeepsTheFirstFrame() {
        let stitcher = makeStitcher(listFrame(0))
        XCTAssertEqual(stitcher.process(listFrame(120), onlyIfRecognised: true), .lost)
        assertList(stitcher, endsAt: 0)
    }

    /// Back up, then down again in uneven steps past the furthest point.
    func testComingDownAgainIsNotMisledByLookAlikeRows() {
        for end in [427, 434] {
            let stitcher = listScrolled(to: end)
            for step in [-90, -200] { stitcher.process(listFrame(end + step), scrollingBack: true) }
            for step in [-60, 120, 190] { stitcher.process(listFrame(end + step)) }
            assertList(stitcher, endsAt: end + 190)
        }
    }

    /// Too fast, then back up as the HUD asks: the page stays lost, and says
    /// so, until it really overlaps the image again.
    func testALostPageIsNotFoundAmongLookAlikeRows() {
        let end = 559, stitcher = listScrolled(to: end)
        for step in [1010, 1110] { XCTAssertEqual(stitcher.process(listFrame(end + step)), .lost) }
        for step in [950, 810, 330] {
            XCTAssertEqual(stitcher.process(listFrame(end + step), scrollingBack: true), .lost, "\(step) further down")
            XCTAssertTrue(stitcher.isLost)
        }
        XCTAssertEqual(stitcher.process(listFrame(end + 70), scrollingBack: true), .scrolled(shift: 70, appendedRows: 70))
        XCTAssertFalse(stitcher.isLost)
        assertList(stitcher, endsAt: end + 70)
    }

    /// A translucent navbar stays at the top once; everything below it is the page.
    func testTranslucentNavbarAppearsOnce() {
        let navbar = 40
        let stitched = stitch(positions) { context, scroll in
            self.drawPage(context, scroll: scroll, height: self.height)
            context.setFillColor(CGColor(red: 0.08, green: 0.08, blue: 0.16, alpha: 0.6))
            context.fill(CGRect(x: 0, y: 0, width: self.width, height: navbar))
        }
        let total = height + positions.last!
        XCTAssertEqual(stitched.height, total)
        let expected = image(height: total) { self.drawPage($0, scroll: 0, height: total) }
        assertSameRows(stitched, expected, rows: navbar..<total)
    }

    /// x.com: only the feed scrolls. Sidebars show once (first frame); below,
    /// their columns are plain background instead of repeated sidebar slices.
    func testFixedSidebarsAppearOnceAndTheFeedIsExact() {
        let feed = 90..<270
        let stitched = stitch(positions) { context, scroll in
            self.drawPage(context, scroll: scroll, height: self.height, columns: feed)
            self.drawPage(context, scroll: 0, height: self.height, columns: 0..<80)
            self.drawPage(context, scroll: 0, height: self.height, columns: 280..<360)
        }
        let total = height + positions.last!
        XCTAssertEqual(stitched.height, total)
        let expected = image(height: total) { self.drawPage($0, scroll: 0, height: total, columns: feed) }
        assertSameRows(stitched, expected, rows: 0..<total, columns: feed)
        // Below the first frame the sidebar columns are one flat colour.
        let below = pixels(stitched, rows: height..<total, columns: 0..<60)
        XCTAssertEqual(Set(stride(from: 0, to: below.count, by: 3).map { below[$0] }).count, 1)
    }

    /// Wikipedia: a short sticky table of contents moves its highlight to the
    /// section scrolling in. Neither that pair nor a highlight region may put
    /// slices of it into the content, and the first frame shows it as seen.
    func testStickyContentsWithAMovingHighlightAppearsOnce() {
        // It follows the page until the header above it has scrolled away.
        let feed = 100..<340, toc = 0..<90, tocRows = 130, header = 50
        let path = [0, 30, 64, 101, 140, 182, 226, 262, 300, 341, 380, 420]
        func contents(_ context: CGContext, scroll: Int) {
            let top = max(0, header - scroll)
            context.saveGState()
            context.clip(to: CGRect(x: toc.lowerBound, y: top, width: toc.count, height: tocRows))
            let item = min(4, scroll / 90)
            context.setFillColor(CGColor(red: 0.75, green: 0.85, blue: 1, alpha: 1))
            context.fill(CGRect(x: toc.lowerBound, y: top + item * 22 + 2, width: toc.count, height: 18))
            self.drawPage(context, scroll: -top, height: tocRows + header, columns: toc)
            context.restoreGState()
        }
        let stitched = stitch(path) { context, scroll in
            self.drawPage(context, scroll: scroll, height: self.height, columns: feed)
            contents(context, scroll: scroll)
        }
        let total = height + path.last!
        XCTAssertEqual(stitched.height, total)
        let expected = image(height: total) { self.drawPage($0, scroll: 0, height: total, columns: feed) }
        assertSameRows(stitched, expected, rows: 0..<total, columns: feed)
        // The contents appears once, as in the first frame.
        let first = image(height: height) { contents($0, scroll: 0) }
        assertSameRows(stitched, first, rows: 0..<(header + tocRows), columns: toc)
        // Below it the column is plain: no slices of the contents.
        let below = pixels(stitched, rows: height..<total, columns: toc)
        XCTAssertEqual(Set(stride(from: 0, to: below.count, by: 3).map { below[$0] }).count, 1)
    }

    /// An article with a contents column beside it that scrolls itself at
    /// half the page's rate.
    private func pageWithContents(_ context: CGContext, scroll: Int, contents: Range<Int>, article: Range<Int>) {
        drawPage(context, scroll: scroll, height: height, columns: article)
        context.saveGState()
        context.clip(to: CGRect(x: contents.lowerBound, y: 0, width: contents.count, height: height))
        drawPage(context, scroll: scroll / 2, height: height, columns: contents)
        context.restoreGState()
    }

    /// Wikipedia with the selection cutting into its contents, which scrolls
    /// itself at its own rate beside the article. The matcher measures such
    /// a side on coarse groups of the columns with detail; those skip the
    /// blank gutter, so the side's group took in the article's first columns
    /// and every line of those strips lost its first letters. The article
    /// must come through whole.
    func testContentsScrollingAtItsOwnRateLeavesTheArticleWhole() {
        let contents = 0..<40, article = 34..<360
        let path = [0, 30, 64, 101, 140, 182, 226, 262, 300, 341, 380, 420]
        let stitched = stitch(path) { context, scroll in
            self.pageWithContents(context, scroll: scroll, contents: contents, article: article)
        }
        let total = height + path.last!
        XCTAssertEqual(stitched.height, total)
        let expected = image(height: total) { self.drawPage($0, scroll: 0, height: total, columns: article) }
        assertSameRows(stitched, expected, rows: 0..<total, columns: article)
    }

    /// Wikipedia's contents scrolling itself beside the article, as in the
    /// test above, with the selection reaching past the screen's bottom
    /// edge: the missing rows stay put like a bar pinned to the bottom. Rows
    /// that came out from under the bar line up in no column, and counted
    /// when judging the side's columns, they made the article look like a
    /// side: the fill wiped up to 400 pixels of its lines.
    func testContentsScrollingAtItsOwnRateAboveAPinnedBarLeavesTheArticleWhole() {
        let contents = 0..<40, article = 34..<360, bar = 70
        let path = [0, 40, 82, 121, 160, 204, 243, 280, 322, 361, 400]
        let stitched = stitch(path) { context, scroll in
            self.pageWithContents(context, scroll: scroll, contents: contents, article: article)
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: self.height - bar, width: self.width, height: bar))
        }
        let total = height + path.last!
        XCTAssertEqual(stitched.height, total)
        let expected = image(height: total) { self.drawPage($0, scroll: 0, height: total, columns: article) }
        assertSameRows(stitched, expected, rows: 0..<(total - bar), columns: article)
    }

    /// The same pair on its own: a side reaching into the article, judged on
    /// rows that reach under the bar, keeps none of the article's columns.
    func testSideFillLeavesTheArticleOnRowsFromUnderAPinnedBar() throws {
        let contents = 0..<40, article = 34..<360, bar = 70, shift = 40
        func frame(_ scroll: Int) -> CGImage {
            image(height: height) { context in
                self.pageWithContents(context, scroll: scroll, contents: contents, article: article)
                context.setFillColor(CGColor(gray: 0, alpha: 1))
                context.fill(CGRect(x: 0, y: self.height - bar, width: self.width, height: bar))
            }
        }
        let previous = try XCTUnwrap(ScrollPixels(frame(100))), current = try XCTUnwrap(ScrollPixels(frame(100 + shift)))
        // The matcher's following rows reach under the bar.
        let trimmed = ScrollStitcher.withoutScrolledContent(0..<60, beside: 0..<width, frame: current, previous: previous,
                                                            shift: shift, rows: 0..<(height - shift))
        let kept = try XCTUnwrap(trimmed)
        // The article's leftmost ink on the rows that scroll in from above the bar.
        let rowsAboveBar = 0..<(height - bar - shift)
        let firstInk = try XCTUnwrap((article.lowerBound..<width).first { x in
            rowsAboveBar.contains { y in (current.luma(x: x, y: y) ?? 255) < 128 }
        })
        XCTAssertLessThanOrEqual(kept.upperBound, firstInk)
        XCTAssertGreaterThanOrEqual(kept.upperBound, 30, "the contents' own columns stay in the fill")
    }

    /// The same pair under a light banner, as Wikipedia's pink donation
    /// banner, over an article whose lines often end early. Rows that come
    /// out from under the banner differ from the white beside a short line
    /// by less than the columns' tolerance; kept, only the line's first
    /// words stood out on them and looked like a side, and the fill wiped
    /// the first 240 pixels of a few lines.
    func testSideFillLeavesTheArticleOnRowsFromUnderALightBanner() throws {
        let contents = 0..<40, article = 34..<360, bar = 70, shift = 40
        func frame(_ scroll: Int) -> CGImage {
            image(height: height) { context in
                // Lines of words; every other one ends a third of the way across,
                // inside the side's reach.
                for row in max(0, scroll / 22 - 1)...((scroll + self.height) / 22 + 1) {
                    var seed = UInt64(row) &* 6364136223846793005 &+ 1442695040888963407
                    func next() -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) }
                    let end = row % 2 == 0 ? article.upperBound - 24 : article.lowerBound + 110
                    var x = article.lowerBound + 10 + next() % 6
                    while x < end {
                        let w = 8 + next() % 30
                        context.setFillColor(CGColor(gray: CGFloat(next() % 70) / 255, alpha: 1))
                        context.fill(CGRect(x: x, y: row * 22 - scroll + 5, width: min(w, end - x), height: 10))
                        x += w + 5 + next() % 9
                    }
                }
                context.saveGState()
                context.clip(to: CGRect(x: contents.lowerBound, y: 0, width: contents.count, height: self.height))
                self.drawPage(context, scroll: scroll / 2, height: self.height, columns: contents)
                context.restoreGState()
                context.setFillColor(CGColor(red: 254 / 255, green: 231 / 255, blue: 230 / 255, alpha: 1))
                context.fill(CGRect(x: 0, y: self.height - bar, width: self.width, height: bar))
            }
        }
        let previous = try XCTUnwrap(ScrollPixels(frame(100))), current = try XCTUnwrap(ScrollPixels(frame(100 + shift)))
        // A side reaching past the short lines' ends, as Wikipedia's
        // contents did (to x=809), judged on rows that reach under the banner.
        let kept = try XCTUnwrap(ScrollStitcher.withoutScrolledContent(0..<160, beside: 0..<width, frame: current,
                                                                       previous: previous, shift: shift,
                                                                       rows: 0..<(height - shift)))
        let rowsAboveBanner = 0..<(height - bar - shift)
        let firstInk = try XCTUnwrap((article.lowerBound..<width).first { x in
            rowsAboveBanner.contains { y in (current.luma(x: x, y: y) ?? 255) < 128 }
        })
        XCTAssertLessThanOrEqual(kept.upperBound, firstInk)
        XCTAssertGreaterThanOrEqual(kept.upperBound, 30, "the contents' own columns stay in the fill")
    }

    /// Vercel: a cookie box floating at the bottom appears once, at the end.
    func testFloatingBottomBoxAppearsOnceAtTheEnd() {
        func box(_ context: CGContext) {
            context.setFillColor(CGColor(gray: 0.15, alpha: 1))
            context.fill(CGRect(x: 10, y: height - 70, width: 170, height: 56))
            context.setFillColor(CGColor(gray: 0.95, alpha: 1))
            context.fill(CGRect(x: 22, y: height - 58, width: 110, height: 9))
            context.fill(CGRect(x: 22, y: height - 38, width: 40, height: 14))
        }
        let stitched = stitch(positions) { context, scroll in
            self.drawPage(context, scroll: scroll, height: self.height)
            box(context)
        }
        let total = height + positions.last!
        XCTAssertEqual(stitched.height, total)
        let expected = image(height: total) { context in
            self.drawPage(context, scroll: 0, height: total)
            context.translateBy(x: 0, y: CGFloat(total - self.height))
            box(context)
        }
        assertSameRows(stitched, expected, rows: 0..<total)
    }

    /// A playing video must appear as one moment, not as strips from
    /// different moments stacked into a staircase.
    func testPlayingVideoIsPastedFromOneFrame() {
        let videoTop = 330, videoColumns = 60..<300
        func video(_ context: CGContext, top: Int, moment: Int) {
            var seed = UInt64(moment) &* 2862933555777941757 &+ 3037000493
            for y in stride(from: 0, to: 120, by: 8) {
                for x in stride(from: videoColumns.lowerBound, to: videoColumns.upperBound, by: 8) {
                    seed = seed &* 6364136223846793005 &+ 1442695040888963407
                    context.setFillColor(CGColor(gray: CGFloat(seed >> 56) / 255, alpha: 1))
                    context.fill(CGRect(x: x, y: top + y, width: 8, height: 8))
                }
            }
        }
        let path = [0, 40, 85, 130, 170, 215, 260, 300]
        let stitched = stitch(path) { context, scroll in
            self.drawPage(context, scroll: scroll, height: self.height)
            video(context, top: videoTop - scroll, moment: scroll)
        }
        let rows = (videoTop + 8)..<(videoTop + 112), columns = (videoColumns.lowerBound + 8)..<(videoColumns.upperBound - 8)
        let got = pixels(stitched, rows: rows, columns: columns)
        let total = height + path.last!
        let moments = path.filter { p in
            let expected = image(height: total) { context in
                self.drawPage(context, scroll: 0, height: total)
                video(context, top: videoTop, moment: p)
            }
            return pixels(expected, rows: rows, columns: columns) == got
        }
        XCTAssertEqual(moments.count, 1, "the video region must match exactly one frame")
        // Everything outside the video is still the page, pixel for pixel.
        let expectedPage = image(height: total) { self.drawPage($0, scroll: 0, height: total) }
        assertSameRows(stitched, expectedPage, rows: 0..<(videoTop - 20))
        assertSameRows(stitched, expectedPage, rows: (videoTop + 140)..<total)
    }

    /// Figma: the cookie box slides up into view after the capture started.
    /// Strips taken while it moved must not keep slices of it; it appears
    /// once, at the end.
    func testABoxThatSlidesInAfterTheStartAppearsOnlyAtTheEnd() {
        func box(_ context: CGContext, rise: Int) {
            let top = height - rise
            context.setFillColor(CGColor(gray: 0.12, alpha: 1))
            context.fill(CGRect(x: 160, y: top, width: 190, height: 90))
            context.setFillColor(CGColor(gray: 0.95, alpha: 1))
            context.fill(CGRect(x: 172, y: top + 14, width: 150, height: 9))
            context.fill(CGRect(x: 172, y: top + 34, width: 120, height: 9))
            context.fill(CGRect(x: 172, y: top + 60, width: 60, height: 16))
        }
        // The box rises 0 → 100 px over the first frames, then stays.
        let path = [0, 30, 62, 95, 128, 160, 195, 230, 262, 300, 333, 370]
        let rises = [0, 25, 50, 75, 100, 100, 100, 100, 100, 100, 100, 100]
        let stitcher = makeStitcher(image(height: height) { self.drawPage($0, scroll: 0, height: self.height) })
        for (position, rise) in zip(path, rises).dropFirst() {
            stitcher.process(image(height: height) { context in
                self.drawPage(context, scroll: position, height: self.height)
                box(context, rise: rise)
            })
        }
        let stitched = stitcher.makeImage()!
        let total = height + path.last!
        XCTAssertEqual(stitched.height, total)
        let expected = image(height: total) { self.drawPage($0, scroll: 0, height: total) }
        // Everything above the final box is the page, with no slices of the box.
        assertSameRows(stitched, expected, rows: 0..<(total - 100), columns: 150..<360)
    }

    /// The mouse pointer sits still over the page while it scrolls, so it
    /// looks like a small changing region. Pasting it would stamp a pointer
    /// into the image again and again (seen on Twitch and x.com).
    /// Booking.com: a cookie panel is held back, so each strip is taken from
    /// just above it, where the pointer rests (turning into a hand over
    /// links, so it isn't held back with the panel). The pointer is appended
    /// with the strips and is in the first frame; each spot is covered with
    /// the same content from a later frame that shows it uncovered. Only the
    /// last strips, which no later frame shows clear of it, may keep it.
    func testThePointerInTheAppendedRowsIsReplacedFromALaterFrame() {
        let panel = 70
        let pointer = CGRect(x: 230, y: height - panel - 30, width: 20, height: 26)
        func box(_ context: CGContext) {
            context.setFillColor(CGColor(gray: 0.15, alpha: 1))
            context.fill(CGRect(x: 0, y: height - panel, width: width, height: panel))
            context.setFillColor(CGColor(gray: 0.95, alpha: 1))
            context.fill(CGRect(x: 22, y: height - panel + 14, width: 110, height: 9))
            context.fill(CGRect(x: 22, y: height - panel + 34, width: 40, height: 14))
        }
        func arrow(_ context: CGContext, hand: Bool = false) {
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(hand ? pointer.insetBy(dx: 3, dy: 0) : pointer)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(pointer.insetBy(dx: hand ? 6 : 4, dy: hand ? 8 : 5))
        }
        let path = [0, 40, 84, 126, 170, 212, 256, 300, 342, 386]
        let stitcher = makeStitcher(image(height: height) { context in
            self.drawPage(context, scroll: 0, height: self.height)
            box(context)
            arrow(context)
        })
        for (index, position) in path.enumerated().dropFirst() {
            stitcher.process(image(height: height) { context in
                self.drawPage(context, scroll: position, height: self.height)
                box(context)
                arrow(context, hand: index % 2 == 1)
            }, pointer: pointer.insetBy(dx: -6, dy: -6))
        }
        let stitched = stitcher.makeImage()!
        let total = height + path.last!
        XCTAssertEqual(stitched.height, total)
        let expected = image(height: total) { self.drawPage($0, scroll: 0, height: total) }
        // Down to the last two strips, the page is exact.
        let lastStrips = path.last! - path[path.count - 3]
        assertSameRows(stitched, expected, rows: 0..<(total - panel - lastStrips))
    }

    /// A pointer resting over a fixed sidebar, outside the scrolling band,
    /// is no spot to patch from the content (and must not trip over the
    /// empty column range).
    func testAPointerOverAFixedSidebarIsLeftAlone() {
        let feed = 90..<270
        let pointer = CGRect(x: 30, y: height - 40, width: 20, height: 26)
        let stitcher = makeStitcher(image(height: height) { context in
            self.drawPage(context, scroll: 0, height: self.height, columns: feed)
            self.drawPage(context, scroll: 0, height: self.height, columns: 0..<80)
        })
        for position in positions.dropFirst() {
            stitcher.process(image(height: height) { context in
                self.drawPage(context, scroll: position, height: self.height, columns: feed)
                self.drawPage(context, scroll: 0, height: self.height, columns: 0..<80)
                context.setFillColor(CGColor(gray: 0, alpha: 1))
                context.fill(pointer)
            }, pointer: pointer.insetBy(dx: -6, dy: -6))
        }
        let stitched = stitcher.makeImage()!
        let total = height + positions.last!
        XCTAssertEqual(stitched.height, total)
        let expected = image(height: total) { self.drawPage($0, scroll: 0, height: total, columns: feed) }
        assertSameRows(stitched, expected, rows: 0..<total, columns: feed)
    }

    /// nature.com: a consent banner over most of the frame is held back, so
    /// little of each frame is left between the navbar and the banner. The
    /// rows that follow the scroll can then begin below where the usable
    /// part of the frame ends; that must give an empty range, not a crash.
    func testATallPanelUnderANavbarLeavingFewRowsDoesNotCrash() {
        let navbar = 40, panel = 196
        func chrome(_ context: CGContext) {
            context.setFillColor(CGColor(red: 0.08, green: 0.08, blue: 0.16, alpha: 0.6))
            context.fill(CGRect(x: 0, y: 0, width: self.width, height: navbar))
            context.setFillColor(CGColor(gray: 0.15, alpha: 1))
            context.fill(CGRect(x: 0, y: self.height - panel, width: self.width, height: panel))
            context.setFillColor(CGColor(gray: 0.95, alpha: 1))
            context.fill(CGRect(x: 22, y: self.height - panel + 20, width: 160, height: 10))
            context.fill(CGRect(x: 22, y: self.height - panel + 60, width: 90, height: 14))
        }
        let path = [0, 20, 44, 66, 90, 112, 136, 160, 182, 206, 230]
        let pointer = CGRect(x: 200, y: navbar + 20, width: 20, height: 26)
        let stitcher = makeStitcher(image(height: height) { context in
            self.drawPage(context, scroll: 0, height: self.height)
            chrome(context)
        })
        for position in path.dropFirst() {
            stitcher.process(image(height: height) { context in
                self.drawPage(context, scroll: position, height: self.height)
                chrome(context)
            }, pointer: pointer)
        }
        XCTAssertGreaterThanOrEqual(stitcher.makeImage()!.height, height)
    }

    /// Under a tall held-back panel the rows that follow the scroll can
    /// begin below the end of the usable frame (nature.com: a crash while
    /// patching the pointer). Derived ranges collapse instead of trapping.
    func testDerivedRowRangesCollapseInsteadOfTrapping() {
        XCTAssertEqual(ScrollStitcher.clampedRange(640, 460), 640..<640)
        XCTAssertEqual(ScrollStitcher.clampedRange(10, 40), 10..<40)
        XCTAssertEqual(ScrollStitcher.clampedRows(640, 460), 640...640)
        XCTAssertEqual(ScrollStitcher.clampedRows(10, 40), 10...40)
    }

    func testTheMousePointerIsNotPastedDownTheImage() {
        let pointer = CGRect(x: 170, y: 140, width: 20, height: 26)
        func arrow(_ context: CGContext) {
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(pointer)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(pointer.insetBy(dx: 4, dy: 5))
        }
        let path = [0, 30, 62, 95, 128, 160, 195, 230, 262, 300]
        let stitcher = makeStitcher(image(height: height) { self.drawPage($0, scroll: 0, height: self.height) })
        for position in path.dropFirst() {
            stitcher.process(image(height: height) { context in
                self.drawPage(context, scroll: position, height: self.height)
                arrow(context)
            }, pointer: pointer.insetBy(dx: -6, dy: -6))
        }
        let stitched = stitcher.makeImage()!
        let total = height + path.last!
        XCTAssertEqual(stitched.height, total)
        let expected = image(height: total) { self.drawPage($0, scroll: 0, height: total) }
        assertSameRows(stitched, expected, rows: 0..<total)
    }

    func testWithPinnedHandlingOffFramesAreStitchedAsCaptured() {
        let stitched = stitch([0, 120], handlesPinnedContent: false) { context, scroll in
            self.drawPage(context, scroll: scroll, height: self.height)
            context.setFillColor(CGColor(gray: 0.15, alpha: 1))
            context.fill(CGRect(x: 0, y: self.height - 40, width: self.width, height: 40))
            context.setFillColor(CGColor(gray: 0.95, alpha: 1))
            context.fill(CGRect(x: 20, y: self.height - 26, width: 100, height: 10))
        }
        XCTAssertEqual(stitched.height, height + 120)
    }
}
