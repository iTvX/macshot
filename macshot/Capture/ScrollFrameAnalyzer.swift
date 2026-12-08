import CoreGraphics
import Foundation

/// Pixel arithmetic for scroll capture grabs: normalising frames into one
/// layout and colour space, and summarising rows to tell whether two grabs
/// show the page at rest. Where the content moved and what is pinned is
/// `ScrollFrameMatcher`'s job.
///
/// Rows are always addressed through a frame's own `bytesPerRow`. Deriving the
/// stride as `width * 4` is wrong whenever the window server pads rows for
/// alignment, and the error compounds row by row.
nonisolated enum ScrollFrameAnalyzer {

    // MARK: - Frames

    /// The one layout every comparison and row copy assumes: 32-bit BGRA with
    /// premultiplied alpha first, little endian — what the window server returns.
    static let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                                         | CGBitmapInfo.byteOrder32Little.rawValue)

    /// An immutable frame in `bitmapInfo` layout.
    struct Frame: @unchecked Sendable {
        let width: Int
        let height: Int
        let bytesPerRow: Int
        let colorSpace: CGColorSpace
        let pixels: Data

        func withPixels<R>(_ body: (UnsafePointer<UInt8>) throws -> R) rethrows -> R {
            try pixels.withUnsafeBytes { buffer in
                try body(buffer.baseAddress!.assumingMemoryBound(to: UInt8.self))
            }
        }

        /// The frame as a `CGImage` over the same bytes, for stitching.
        func makeImage() -> CGImage? {
            guard let provider = CGDataProvider(data: pixels as CFData) else { return nil }
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                           bytesPerRow: bytesPerRow, space: colorSpace, bitmapInfo: ScrollFrameAnalyzer.bitmapInfo,
                           provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
    }

    /// The colour space frames are normalised into: the image's own when it is
    /// RGB, sRGB otherwise.
    static func workingColorSpace(for image: CGImage) -> CGColorSpace {
        if let space = image.colorSpace, space.model == .rgb { return space }
        return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    /// Converts `image` into the shared layout and `colorSpace`. Images already
    /// in that layout share their bytes instead of being redrawn.
    static func frame(from image: CGImage, colorSpace: CGColorSpace? = nil) -> Frame? {
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return nil }
        let (rowBytes, rowOverflow) = width.multipliedReportingOverflow(by: 4)
        let (byteCount, sizeOverflow) = rowBytes.multipliedReportingOverflow(by: height)
        guard !rowOverflow, !sizeOverflow else { return nil }
        let space = colorSpace ?? workingColorSpace(for: image)

        if image.bitsPerComponent == 8, image.bitsPerPixel == 32,
           image.alphaInfo == .premultipliedFirst,
           image.bitmapInfo.intersection(.byteOrderMask) == .byteOrder32Little,
           let source = image.colorSpace, CFEqual(source, space),
           image.bytesPerRow >= rowBytes,
           let data = image.dataProvider?.data,
           CFDataGetLength(data) >= image.bytesPerRow * (height - 1) + rowBytes {
            return Frame(width: width, height: height, bytesPerRow: image.bytesPerRow,
                         colorSpace: space, pixels: data as Data)
        }

        var pixels = Data(count: byteCount)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: rowBytes, space: space, bitmapInfo: bitmapInfo.rawValue) else { return false }
            context.interpolationQuality = .none
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        return Frame(width: width, height: height, bytesPerRow: rowBytes, colorSpace: space, pixels: pixels)
    }

    /// Columns that take part in matching: everything except a strip down the
    /// right edge, where a scrollbar thumb moves at its own pace.
    static func matchingColumns(width: Int, scrollbarAllowance: Int) -> Range<Int> {
        let margin = max(0, min(scrollbarAllowance, width / 8))
        return 0..<max(1, width - margin)
    }

    // MARK: - Row signatures

    /// A compact summary of every row: the mean brightness of narrow vertical
    /// bands. Enough to tell rows apart without comparing every pixel again for
    /// each candidate offset.
    struct RowSignature: Sendable {
        let rows: Int
        let bins: Int
        /// Column where each band starts, plus the end of the last one.
        let binEdges: [Int]
        /// `rows × bins` band means, 0…255.
        let values: [UInt8]
        /// Rows with visible structure: varied across the row, or different from
        /// a neighbour. A blank row matches anything, so it can't vouch for an
        /// alignment.
        let informative: [Bool]
    }

    /// Mean per-band difference (0…255) below which two rows count as the same.
    static let rowTolerance = 2
    /// Per-band difference allowed when deciding a row is unchanged.
    static let bandTolerance = 3

    static func signature(of frame: Frame, columns: Range<Int>) -> RowSignature {
        let lower = max(0, min(columns.lowerBound, frame.width - 1))
        let upper = max(lower + 1, min(columns.upperBound, frame.width))
        let span = upper - lower
        let bins = max(1, min(64, span / 32))
        var edges = [Int](repeating: 0, count: bins + 1)
        for bin in 0...bins { edges[bin] = lower + span * bin / bins }

        var values = [UInt8](repeating: 0, count: frame.height * bins)
        frame.withPixels { base in
            values.withUnsafeMutableBufferPointer { output in
                for y in 0..<frame.height {
                    let row = base + y * frame.bytesPerRow
                    for bin in 0..<bins {
                        let start = edges[bin], end = edges[bin + 1]
                        let step = max(1, (end - start) / 20)
                        var sum = 0, samples = 0
                        var x = start
                        while x < end {
                            let pixel = row + x * 4
                            sum += Int(pixel[0]) + Int(pixel[1]) + Int(pixel[2])
                            samples += 1
                            x += step
                        }
                        output[y * bins + bin] = UInt8(min(255, (sum + samples * 3 / 2) / max(1, samples * 3)))
                    }
                }
            }
        }

        var informative = [Bool](repeating: false, count: frame.height)
        values.withUnsafeBufferPointer { v in
            for y in 0..<frame.height {
                let row = y * bins
                var low = 255, high = 0
                for bin in 0..<bins {
                    let value = Int(v[row + bin])
                    low = min(low, value); high = max(high, value)
                }
                if high - low > bandTolerance { informative[y] = true; continue }
                // A uniform row still marks a position when it differs from the
                // row beside it (a rule, a border, the edge of a block).
                if y > 0, rowDistance(v, row, v, row - bins, bins) > rowTolerance * bins {
                    informative[y] = true
                } else if y + 1 < frame.height, rowDistance(v, row, v, row + bins, bins) > rowTolerance * bins {
                    informative[y] = true
                }
            }
        }
        return RowSignature(rows: frame.height, bins: bins, binEdges: edges, values: values, informative: informative)
    }

    /// Sum of per-band differences between two rows.
    @inline(__always)
    private static func rowDistance(_ a: UnsafeBufferPointer<UInt8>, _ aStart: Int,
                                    _ b: UnsafeBufferPointer<UInt8>, _ bStart: Int, _ bins: Int) -> Int {
        var total = 0
        for bin in 0..<bins { total += abs(Int(a[aStart + bin]) - Int(b[bStart + bin])) }
        return total
    }

    // MARK: - Unchanged rows

    /// Rows that show the same thing at the same place in both frames: pinned
    /// headers and footers, and blank rows. None of them can say how far the
    /// content moved. A few differing bands (a blinking caret, a spinner) still
    /// count as unchanged.
    static func unchangedRows(_ a: RowSignature, _ b: RowSignature) -> [Bool] {
        guard a.rows == b.rows, a.bins == b.bins else { return [Bool](repeating: false, count: b.rows) }
        let required = (a.bins * 9 + 9) / 10
        var result = [Bool](repeating: false, count: a.rows)
        a.values.withUnsafeBufferPointer { av in
            b.values.withUnsafeBufferPointer { bv in
                for y in 0..<a.rows {
                    let start = y * a.bins
                    var same = 0
                    for bin in 0..<a.bins where abs(Int(av[start + bin]) - Int(bv[start + bin])) <= bandTolerance {
                        same += 1
                    }
                    result[y] = same >= required
                }
            }
        }
        return result
    }

    /// How two grabs of the same rectangle relate.
    struct Comparison: Sendable {
        /// Per row: the same in both grabs (see `unchangedRows`).
        let unchanged: [Bool]
        /// Rows with structure in either grab.
        let informativeRows: Int
        /// Of those, the rows that changed.
        let changedInformativeRows: Int
        /// Share of all rows that changed, 0…1.
        let changedFraction: Double
        /// Per band: it changes along with the scrolling content. Bands that
        /// stay put while rows around them change — a sidebar, another window
        /// overlapping the selection, a blank margin — can't follow an offset
        /// and are left out of matching.
        let movingBins: [Bool]

        /// Nothing scrolled — at most a small local change such as a caret, a
        /// spinner or a hover highlight. Scrolling changes nearly every row
        /// that has content, however sparse the page.
        var isAtRest: Bool { changedInformativeRows <= max(2, informativeRows * 15 / 100) }

        /// Practically pixel-identical: one grab can stand in for the other.
        var isIdentical: Bool { changedFraction <= 0.02 }
    }

    static func compare(_ a: RowSignature, _ b: RowSignature) -> Comparison {
        let unchanged = unchangedRows(a, b)
        var informative = 0, changedInformative = 0, changed = 0
        for y in 0..<unchanged.count {
            if !unchanged[y] { changed += 1 }
            let hasContent = (y < a.informative.count && a.informative[y])
                || (y < b.informative.count && b.informative[y])
            guard hasContent else { continue }
            informative += 1
            if !unchanged[y] { changedInformative += 1 }
        }
        let fraction = unchanged.isEmpty ? 0 : Double(changed) / Double(unchanged.count)
        return Comparison(unchanged: unchanged, informativeRows: informative,
                          changedInformativeRows: changedInformative, changedFraction: fraction,
                          movingBins: movingBins(a, b, unchanged: unchanged))
    }

    /// Bands that differ in more than a tenth of the rows that changed. With
    /// fewer than two such bands, every band counts.
    static func movingBins(_ a: RowSignature, _ b: RowSignature, unchanged: [Bool]) -> [Bool] {
        let bins = b.bins
        guard a.rows == b.rows, a.bins == bins, unchanged.count == a.rows else {
            return [Bool](repeating: true, count: bins)
        }
        var differing = [Int](repeating: 0, count: bins)
        var changedRows = 0
        a.values.withUnsafeBufferPointer { av in
            b.values.withUnsafeBufferPointer { bv in
                for y in 0..<a.rows where !unchanged[y] {
                    changedRows += 1
                    let start = y * bins
                    for bin in 0..<bins where abs(Int(av[start + bin]) - Int(bv[start + bin])) > bandTolerance {
                        differing[bin] += 1
                    }
                }
            }
        }
        let moving = differing.map { $0 * 10 > changedRows }
        return moving.filter { $0 }.count >= 2 ? moving : [Bool](repeating: true, count: bins)
    }
}
