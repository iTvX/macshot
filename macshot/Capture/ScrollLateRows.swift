import CoreGraphics

/// Rows that were still blank when they were appended.
///
/// A browser shows what scrolled into view before it has drawn it: for a frame
/// or two the lower end of the page is plain background, which may cut through
/// a line of text. Stitched as first seen, those lines were missing from the
/// image although every frame was in the right place. So a strip that ends in
/// blank rows is looked at again in the frames that follow, and copied from
/// there once it holds something and the lines around it agree.
nonisolated struct ScrollLateRows {

    private struct Blank {
        var rows: Range<Int>
        var looks = 0
        var isDrawn = false
    }
    /// Image rows, top to bottom.
    private var blanks: [Blank] = []

    /// Fewer rows than this are the space between two lines.
    private static let minimumRows = 6
    /// Looks at the same rows before they count as blank: about half a second.
    private static let maximumLooks = 12
    /// How far from the blank to look for lines to compare, and how many rows
    /// of them are needed.
    private static let reach = 160, neighbours = 8
    /// Luma differences up to this are noise.
    private static let noise = 12

    var isEmpty: Bool { blanks.isEmpty }

    /// What a scroll bar may take up at the right edge of an image this wide.
    static func scrollBarWidth(in width: Int) -> Int { max(2, width / 64) }

    /// Call after `strip` was appended to `canvas`.
    mutating func appended(_ strip: Range<Int>, to canvas: ScrollCanvas, columns: [Int]) {
        guard !columns.isEmpty, !strip.isEmpty else { return }
        let lumas = canvas.lumas(columns: columns, rows: strip)
        guard lumas.count == strip.count * columns.count else { return }
        var first = strip.upperBound
        while first > strip.lowerBound,
              Self.ink(lumas, row: first - 1 - strip.lowerBound, width: columns.count) == 0 { first -= 1 }
        // Not drawn for longer than one strip.
        if first == strip.lowerBound, let last = blanks.last, last.rows.upperBound == first, !last.isDrawn {
            blanks[blanks.count - 1] = Blank(rows: last.rows.lowerBound..<strip.upperBound)
        } else if strip.upperBound - first >= Self.minimumRows {
            blanks.append(Blank(rows: first..<strip.upperBound))
        }
    }

    /// The rows that `frame` shows drawn by now, to be copied from it.
    /// - Parameters:
    ///   - top: the image row of the frame's top.
    ///   - visible: image rows that the frame shows, without what is pinned.
    mutating func drawn(in frame: ScrollPixels, top: Int, visible: Range<Int>, columns: [Int], canvas: ScrollCanvas) -> [Range<Int>] {
        guard !columns.isEmpty else { return [] }
        var drawn: [Range<Int>] = []
        blanks = blanks.compactMap { blank in
            // Gone past the top, or cut off with the end of the image.
            guard blank.rows.lowerBound >= visible.lowerBound, blank.rows.upperBound <= canvas.rows else { return nil }
            guard blank.rows.upperBound <= visible.upperBound else { return blank }
            var blank = blank
            blank.looks += 1
            let (differing, compared, _) = Self.compare(blank.rows, frame, top: top, columns: columns, canvas: canvas)
            if differing >= 8, differing * 1000 >= compared {
                // It may still be fading in: keep looking until it stays.
                if Self.surroundingsAgree(blank.rows, frame, top: top, visible: visible, columns: columns, canvas: canvas) {
                    drawn.append(blank.rows)
                    blank.isDrawn = true
                }
            } else if blank.isDrawn, blank.rows.upperBound + Self.neighbours <= canvas.rows {
                // Once more with the rows below: only they tell the edge of a
                // box that began in the blank from a line that stays put.
                if Self.surroundingsAgree(blank.rows, frame, top: top, visible: visible, columns: columns, canvas: canvas) {
                    drawn.append(blank.rows)
                }
                return nil
            }
            return blank.looks < Self.maximumLooks ? blank : nil
        }
        return drawn
    }

    /// The columns to copy `rows` in: those where the frame agrees with the
    /// image above and below. A sidebar's place in the image is another one.
    /// Whether a column stayed put so far doesn't tell: one that holds nothing
    /// but the bullets of a list mostly did.
    /// - Parameter previous: the frame before, with the same pixels where
    ///   something beside the rows doesn't scroll.
    static func scrollingColumns(beside rows: Range<Int>, in frame: ScrollPixels, top: Int, visible: Range<Int>,
                                 canvas: ScrollCanvas, before previous: ScrollPixels?) -> [Range<Int>] {
        let limits = visible.clamped(to: 0..<canvas.rows), width = 8
        let above = max(limits.lowerBound, rows.lowerBound - 2 * reach)..<max(limits.lowerBound, rows.lowerBound)
        let below = min(limits.upperBound, rows.upperBound)..<min(limits.upperBound, rows.upperBound + 2 * reach)
        // Groups of blocks that hold something, apart from the next by a gap.
        var groups: [(columns: Range<Int>, ink: Int, still: Int)] = []
        for start in stride(from: 0, to: canvas.width, by: width) {
            let block = start..<min(canvas.width, start + width)
            var ink = 0, still = 0
            for x in block {
                // The edge of a box runs on from the rows above or below, and
                // looks the same wherever the page is.
                let runsOn = [rows.lowerBound - 1, rows.upperBound].contains { row in
                    guard limits.contains(row), let line = canvas.luma(row: row, x: x),
                          let blank = canvas.luma(row: min(max(row, rows.lowerBound), rows.upperBound - 1), x: x) else { return false }
                    return abs(line - blank) > noise
                }
                for row in rows {
                    guard let value = frame.luma(x: x, y: row - top), let blank = canvas.luma(row: row, x: x),
                          abs(value - blank) > noise else { continue }
                    ink += 1
                    if !runsOn, let before = previous?.luma(x: x, y: row - top), abs(value - before) <= noise { still += 1 }
                }
            }
            let differing = [above, below].reduce(0) {
                $0 + compare($1, frame, top: top, columns: Array(block), canvas: canvas).differing
            }
            guard ink > 0, differing <= width else { continue }
            if let last = groups.last, start - last.columns.upperBound <= 2 * width {
                groups[groups.count - 1] = (last.columns.lowerBound..<block.upperBound, last.ink + ink, last.still + still)
            } else { groups.append((block, ink, still)) }
        }
        return groups.filter { group in
            group.columns.lowerBound < canvas.width - scrollBarWidth(in: canvas.width)
                && (group.ink < 16 || group.still * 20 < group.ink * 19)
        }.map(\.columns)
    }

    /// Whether the lines next to `rows` are the same in the frame: it is placed
    /// right there, and nothing floats over them.
    private static func surroundingsAgree(_ rows: Range<Int>, _ frame: ScrollPixels, top: Int, visible: Range<Int>,
                                          columns: [Int], canvas: ScrollCanvas) -> Bool {
        let limits = visible.clamped(to: 0..<canvas.rows)
        var differing = 0, ink = 0, lines = 0
        for down in [false, true] {
            var row = down ? rows.upperBound : rows.lowerBound - 1, found = 0
            for _ in 0..<reach where limits.contains(row) && found < neighbours {
                let result = compare(row..<(row + 1), frame, top: top, columns: columns, canvas: canvas)
                if result.ink > 0 { found += 1 }
                differing += result.differing; ink += result.ink
                row += down ? 1 : -1
            }
            lines += found
        }
        return lines >= neighbours && differing * 10 <= ink
    }

    /// Samples that differ between the frame and the image, and those that hold
    /// something in the image.
    private static func compare(_ rows: Range<Int>, _ frame: ScrollPixels, top: Int, columns: [Int],
                                canvas: ScrollCanvas) -> (differing: Int, compared: Int, ink: Int) {
        let lumas = canvas.lumas(columns: columns, rows: rows)
        guard lumas.count == rows.count * columns.count else { return (0, 0, 0) }
        var differing = 0, ink = 0
        for (index, row) in rows.enumerated() {
            for (column, x) in columns.enumerated() {
                guard let value = frame.luma(x: x, y: row - top) else { continue }
                if abs(value - Int(lumas[index * columns.count + column])) > noise { differing += 1 }
            }
            ink += Self.ink(lumas, row: index, width: columns.count)
        }
        return (differing, lumas.count, ink)
    }

    /// Samples of a row that stand out from its first one.
    private static func ink(_ lumas: [UInt8], row: Int, width: Int) -> Int {
        let start = row * width, background = Int(lumas[start])
        return lumas[start..<(start + width)].reduce(0) { $0 + (abs(Int($1) - background) > noise ? 1 : 0) }
    }
}
