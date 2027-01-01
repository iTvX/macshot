import CoreGraphics

/// Finds where a frame sits in the page stitched so far, for a page scrolled
/// back over rows that are already in the image.
///
/// `ScrollFrameMatcher` compares a frame with the one before it and refuses a
/// large jump back, which while scrolling down is nearly always look-alike
/// content. A flick back up is such a jump. Here the rows themselves are the
/// evidence: a page scrolled back shows the same pixels again, so the frame
/// must agree with the image at one place, clearly better than at any other.
///
/// A row counts by how rare it is. In a list, the icon, the label and the rule
/// of every entry fit everywhere and say nothing about which entry this is;
/// the words do. A row that fits nowhere counts in full, against every place.
/// So a frame that isn't in the image gets next to no agreement (a quarter at
/// most, on pages of text, lists and photographs), and one that is keeps most
/// of it with a video playing in the middle. Pages whose blocks differ by a few
/// digits are told apart by a second, closer look at the places that fit.
///
/// Not part of upstream's matcher; keep it separate when syncing.
nonisolated struct ScrollPageLocator {

    /// Columns compared per row, and rows compared per frame.
    static let maximumColumns = 48, maximumRows = 32
    /// Fewer rows with something in them than this prove nothing.
    static let minimumRows = 8

    /// A frame row that holds something: its values, and how much there is to
    /// recognise it by (the sum of their differences from its background).
    private struct Probe {
        let row: Int, values: [Int], detail: Int
        /// How many places in reach it doesn't tell apart, as 1 over that.
        var weight = 1.0
    }

    private let probes: [Probe]
    /// Every row that holds something, to tell neighbouring rows apart.
    private let details: [Probe]
    private let columns: [Int]
    /// The frame, and the rows and columns for a closer look. A header that
    /// only shows once the page is scrolled, or scrolled back up, is in no
    /// strip: the top sixth isn't looked at.
    private let frame: ScrollPixels, closeRows: [Int], closeColumns: [Int]
    private let canvas: ScrollCanvas
    /// Image rows the frame's top may be at.
    private let reach: ClosedRange<Int>
    /// For each probe, whether it fits with the frame's top at each row of `reach`.
    private let fits: [Bool]

    /// - Parameters:
    ///   - rows: frame rows that scroll (below a sticky header, above a pinned bottom).
    ///   - columns: pixel columns that scroll (no sidebars).
    ///   - lowest: the furthest down the frame can be. It may reach past the
    ///     image's end, where only the rows above that are compared.
    /// Nil when the frame holds too little to recognise it by.
    init?(frame: ScrollPixels, rows: Range<Int>, columns all: [Int], in canvas: ScrollCanvas, lowest: Int) {
        let step = max(1, (all.count + Self.maximumColumns - 1) / Self.maximumColumns)
        let columns = stride(from: 0, to: all.count, by: step).map { all[$0] }
        let rows = max(0, rows.lowerBound)..<max(0, rows.lowerBound, min(frame.height, rows.upperBound))
        guard columns.count >= 8, !rows.isEmpty, lowest >= 0 else { return nil }

        var probes: [Probe] = []
        for row in rows {
            let values = columns.compactMap { frame.luma(x: $0, y: row) }
            guard values.count == columns.count else { continue }
            let background = values.sorted()[values.count / 2]
            let detail = values.reduce(0) { $0 + abs($1 - background) }
            if detail >= 120 { probes.append(Probe(row: row, values: values, detail: detail)) }
        }
        guard probes.count >= Self.minimumRows else { return nil }
        let details = probes
        if details.count > Self.maximumRows {
            // Spread over the frame's height, not over the rows found: a video
            // has something in every row, lines of text in fewer than half.
            probes = (0..<Self.maximumRows).compactMap { band in
                let from = rows.lowerBound + rows.count * band / Self.maximumRows
                let to = rows.lowerBound + rows.count * (band + 1) / Self.maximumRows
                let inBand = details.filter { (from..<to).contains($0.row) }
                return inBand.isEmpty ? nil : inBand[inBand.count / 2]
            }
            guard probes.count >= Self.minimumRows else { return nil }
        }

        // At least a quarter of the frame has to lie in the image.
        let reach = -(rows.upperBound - rows.count / 4)...lowest
        let page = canvas.lumas(columns: columns, rows: 0..<canvas.rows), pageRows = canvas.rows, width = columns.count
        var fits = [Bool](repeating: false, count: probes.count * reach.count)
        page.withUnsafeBufferPointer { page in
            for index in probes.indices {
                let probe = probes[index]
                // A row agrees when it differs by less than a fifth of its own detail.
                let allowed = probe.detail / 5
                var places = 0, last = Int.min
                for row in max(0, reach.lowerBound + probe.row)..<max(0, min(pageRows, reach.upperBound + probe.row + 1)) {
                    var difference = 0
                    for column in 0..<width {
                        difference += abs(probe.values[column] - Int(page[row * width + column]))
                        if difference > allowed { break }
                    }
                    guard difference <= allowed else { continue }
                    fits[index * reach.count + row - probe.row - reach.lowerBound] = true
                    // Neighbouring rows, in a letter's stem or a smooth
                    // picture, are one place.
                    if last == .min || row - last > Self.neighbours { places += 1 }
                    last = row
                }
                probes[index].weight = 1 / Double(max(1, places))
            }
        }
        (self.probes, self.details, self.columns) = (probes, details, columns)
        (self.canvas, self.reach, self.fits) = (canvas, reach, fits)
        self.frame = frame
        closeRows = details.map(\.row).filter { $0 >= rows.lowerBound + rows.count / 6 }
        closeColumns = stride(from: 0, to: all.count, by: max(1, all.count / 400)).map { all[$0] }
    }

    /// Rows this close together that both fit are the same place.
    private static let neighbours = 3

    /// How much of what there is to compare agrees with the frame's top at
    /// `top`, and the rest of what the frame holds; nil without enough rows.
    private func evidence(at top: Int) -> (matched: Double, compared: Double)? {
        guard reach.contains(top) else { return nil }
        var matched = 0.0, compared = 0.0, rows = 0
        for (index, probe) in probes.enumerated() where (0..<canvas.rows).contains(top + probe.row) {
            rows += 1
            compared += probe.weight
            if fits[index * reach.count + top - reach.lowerBound] { matched += probe.weight }
        }
        return rows >= Self.minimumRows ? (matched, compared) : nil
    }

    /// How well the frame fits at `top`, from 0 to 1, by the rows it shares
    /// with the image; nil when those are too few to tell.
    func agreement(at top: Int) -> Double? {
        evidence(at: top).map { $0.matched / $0.compared }
    }

    /// The image row the frame's top sits at, or nil when no place, or more
    /// than one, fits. Negative when the frame begins above the image.
    /// - Parameters:
    ///   - share: how much of the frame has to agree, from 0 to 1. A video, a
    ///     menu or a lazily loaded picture may differ.
    ///   - exactly: accept only a place where hardly any row differs at all,
    ///     and at least half of the frame can be compared.
    func top(share needed: Double, exactly: Bool = false) -> Int? {
        let total = probes.reduce(0) { $0 + $1.weight }
        // Places that fit, as runs of neighbouring rows: in a smooth picture
        // the rows next to the right one fit too.
        var places: [(rows: ClosedRange<Int>, share: Double)] = []
        for top in reach {
            guard let evidence = evidence(at: top) else { continue }
            // A thin overlap fits by chance more easily, so it counts as if
            // half the frame had been compared.
            let share = evidence.matched / max(evidence.compared, total / 2)
            guard share >= needed * 0.75 else { continue }
            if let last = places.last, top - last.rows.upperBound <= Self.neighbours {
                places[places.count - 1] = (last.rows.lowerBound...top, max(last.share, share))
            } else {
                places.append((top...top, share))
            }
        }
        guard let best = places.map(\.share).max(), best >= needed else { return nil }
        places.removeAll { $0.share <= best * 0.75 }
        // Content that repeats fits in several places: leave it to the matcher.
        guard places.count <= Self.maximumPlaces else { return nil }
        let tops = places.compactMap { closest(in: ($0.rows.lowerBound - 1)...($0.rows.upperBound + 1)) }
        // What changed since differs at every place; the right one has only that.
        let ranked = tops.map { (top: $0, differing: differingRows(at: $0)) }.sorted { $0.differing < $1.differing }
        guard let first = ranked.first, ranked.count == 1 || ranked[1].differing >= first.differing + 0.04 else { return nil }
        // Rows that are in one place only say that it is this one. In a list
        // whose entries differ by a number there may be none, and where less
        // than half of the frame can be compared, the number may just not be in
        // that part: then hardly anything may differ.
        let compared = closeRows.filter { (0..<canvas.rows).contains(first.top + $0) }.count
        guard exactly || ranked.count > 1 || !isRecognised(at: first.top) else { return first.top }
        guard compared * 2 >= closeRows.count else { return nil }
        if exactly || !isRecognised(at: first.top), first.differing > 0.02 { return nil }
        return first.top
    }

    /// Whether rows that fit nowhere else fit with the frame's top at `top`.
    private func isRecognised(at top: Int) -> Bool {
        guard reach.contains(top) else { return false }
        return probes.indices.filter { probes[$0].weight == 1 && fits[$0 * reach.count + top - reach.lowerBound] }.count >= 2
    }

    /// More places than this that fit about equally are a pattern.
    private static let maximumPlaces = 8

    /// The share of rows that differ from the image, by anything as large as a
    /// digit, with the frame's top at `top`.
    private func differingRows(at top: Int) -> Double {
        let rows = closeRows.filter { (0..<canvas.rows).contains(top + $0) }
        guard let first = rows.first, let last = rows.last, rows.count >= Self.minimumRows else { return 1 }
        let page = canvas.lumas(columns: closeColumns, rows: (top + first)..<(top + last + 1))
        let differing = rows.filter { row in
            let base = (row - first) * closeColumns.count
            var pixels = 0
            for (index, x) in closeColumns.enumerated() where abs((frame.luma(x: x, y: row) ?? 0) - Int(page[base + index])) > 24 {
                pixels += 1
                if pixels == 2 { return true }
            }
            return false
        }
        return Double(differing.count) / Double(rows.count)
    }

    /// The row of `tops` that fits closest. Rows that changed count the same
    /// everywhere, so they don't decide it.
    private func closest(in tops: ClosedRange<Int>) -> Int? {
        let first = max(0, tops.lowerBound + details[0].row)
        let last = min(canvas.rows, tops.upperBound + details[details.count - 1].row + 1)
        let page = canvas.lumas(columns: columns, rows: first..<max(first, last))
        func difference(at top: Int) -> Double {
            var sum = 0, compared = 0
            for detail in details where (0..<canvas.rows).contains(top + detail.row) {
                let base = (top + detail.row - first) * columns.count
                var difference = 0
                for column in columns.indices { difference += abs(detail.values[column] - Int(page[base + column])) }
                sum += min(difference, detail.detail)
                compared += 1
            }
            return compared == 0 ? .infinity : Double(sum) / Double(compared)
        }
        return tops.map { (top: $0, difference: difference(at: $0)) }.min { $0.difference < $1.difference }?.top
    }
}
