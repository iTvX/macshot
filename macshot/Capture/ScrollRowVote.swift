/// Where pieces of one frame are found again, pixel for pixel, in the frame
/// before it.
///
/// `ScrollFrameMatcher` first looks for the shift on rows averaged in fours,
/// and compares only the few places that look best there in full. In evenly
/// spaced text a shift that isn't a multiple of four averages into something
/// else, so the true one could be missing from that list; then the best of
/// the wrong ones was stitched. Among places that score alike it takes the one
/// closest to the motion before, which is a guess, and when the page jumped
/// (Page Down) it took content that merely looked similar.
///
/// A page that scrolls shows the same pixels again, so this counts them: every
/// piece of a row found again votes for the shift between the two places, in
/// proportion to how rare it is. On pages of text the true shift accounts for
/// nearly everything that moved, and a wrong one for less than half. What
/// changes while it scrolls (a video, a page over a fixed gradient) isn't found
/// again, and there the matcher decides as before.
///
/// Not part of upstream's matcher; keep it separate when syncing.
nonisolated struct ScrollRowVote {

    /// The shifts with the most votes, best first: places to compare in full.
    let shifts: [Int]
    /// The shift that accounts for most of what moved, when one clearly does.
    let certain: Int?

    /// What speaks for a shift.
    struct Evidence: Equatable, Sendable {
        /// Nothing else accounts for what moved.
        var isCertain = false
        /// The frame is taken to be where the previous one was.
        var stays = false
        /// How much of what moved is found again exactly, by how rare it is.
        var share = 0.0
        /// Pieces that moved and are in one place in each frame, and how many of
        /// them are where the shift puts them. They tell look-alike entries
        /// of a list apart.
        var unique = 0, uniqueFound = 0
        /// How many of them are at least similar there.
        var uniqueSimilar = 0
        /// How much of what moved is at least similar there.
        var similar = 0.0
        /// The mean difference is well below what the frame holds.
        var isClose = false

        /// At least one in `parts` of what is in one place only is found again.
        func findsUniquePieces(oneIn parts: Int) -> Bool { uniqueFound >= max(ScrollRowVote.minimumUnique, unique / parts) }

        /// Whether the shift only joins content that looks alike: the page
        /// jumped, and no row of the frame before is in this one.
        /// - Parameter exactly: this page has shown the same pixels again when
        ///   scrolled, so that much can be asked for.
        /// - Parameter isFarAhead: the shift is well beyond the motion before.
        ///   Nearly always that is a jump, so similar content isn't enough.
        func isLookAlike(repeatingExactly exactly: Bool, isFarAhead: Bool) -> Bool {
            if isCertain { return false }
            if exactly, isFarAhead { return !findsUniquePieces(oneIn: 6) && (unique < 20 || uniqueSimilar * 5 < unique * 4) }
            // Next to nothing stayed where it was: the page didn't rest.
            if stays { return exactly && similar < 0.3 && !findsUniquePieces(oneIn: 20) }
            // All but the numbers of the entries fits.
            if share >= 0.5, unique >= 6, uniqueFound * 10 < unique * 3 { return true }
            guard exactly else { return !findsUniquePieces(oneIn: 20) && similar < 0.3 && !isClose }
            // A few are found again by chance. Icons, labels and rules are
            // alike all over a list; what is in one place only isn't.
            return !findsUniquePieces(oneIn: 10) && (similar < 0.5 || (unique >= 20 && uniqueSimilar * 2 < unique))
        }
    }

    /// Pieces found in more places than this say nothing about the shift.
    private static let maximumPlaces = 24
    private static let maximumShifts = 2
    /// Votes a shift needs to be worth comparing, and to be certain.
    private static let minimumVotes = 4.0, certainVotes = 12.0
    /// The share of what moved that a certain shift accounts for. Wrong ones
    /// reached 0.45 on a page of similar entries, right ones 0.98.
    private static let certainShare = 0.6
    /// The share of it that is at least similar at the closest shift. Half a
    /// row off it was 0.79 and more, and where a page had jumped up to 0.71.
    private static let closeShare = 0.75
    /// Pieces in one place only that have to be found again. Without any, a
    /// list whose entries differ by a number fits at every entry.
    static let minimumUnique = 8

    /// A row's values in one group of columns, as keys; nil where they hold
    /// nothing. By groups: beside a video or a sidebar, whole rows differ.
    private struct Keys {
        let columns: Range<Int>
        let before: [UInt64?], after: [UInt64?]
        /// The rows of `before` with each key.
        let rows: [UInt64: [Int]]
        /// In how many places each key is, before and after.
        let placesBefore: [UInt64: Int], placesAfter: [UInt64: Int]
    }
    /// Rows this close together with the same key are one place: a letter's
    /// stem or a block of colour looks the same for several rows.
    private static let neighbours = 3
    private let groups: [Keys]
    private let previous: ScrollFrameMatcher.Features, current: ScrollFrameMatcher.Features

    /// - Parameter limits: the shifts to consider.
    init(previous: ScrollFrameMatcher.Features, current: ScrollFrameMatcher.Features, within limits: ClosedRange<Int>) {
        (self.previous, self.current) = (previous, current)
        let width = current.width, height = current.height
        guard width > 0, height > 0, previous.width == width, previous.height == height else {
            (shifts, certain, groups) = ([], nil, [])
            return
        }
        func keys(_ features: ScrollFrameMatcher.Features, _ columns: Range<Int>) -> [UInt64?] {
            features.values.withUnsafeBufferPointer { values in
                (0..<height).map { row in
                    var key: UInt64 = 14_695_981_039_346_656_037, low = Float.infinity, high = -Float.infinity
                    for index in (row * width + columns.lowerBound)..<(row * width + columns.upperBound) {
                        let value = values[index]
                        low = min(low, value); high = max(high, value)
                        key = (key ^ UInt64(bitPattern: Int64(value.rounded()))) &* 1_099_511_628_211
                    }
                    return high - low >= 24 ? key : nil
                }
            }
        }
        func rows(_ keys: [UInt64?]) -> [UInt64: [Int]] {
            var rows: [UInt64: [Int]] = [:]
            for (row, key) in keys.enumerated() { if let key { rows[key, default: []].append(row) } }
            return rows
        }
        func places(_ rows: [UInt64: [Int]]) -> [UInt64: Int] {
            rows.mapValues { rows in zip(rows, rows.dropFirst()).reduce(1) { $1.1 - $1.0 > Self.neighbours ? $0 + 1 : $0 } }
        }
        groups = ScrollFrameMatcher.columnGroups(width: width).map { columns in
            let before = keys(previous, columns), after = keys(current, columns), rowsBefore = rows(before)
            return Keys(columns: columns, before: before, after: after, rows: rowsBefore,
                        placesBefore: places(rowsBefore), placesAfter: places(rows(after)))
        }

        var votes = [Double](repeating: 0, count: limits.count)
        var found = [Int](repeating: 0, count: limits.count), unique = found
        // What moved, by row, and how many pieces stayed where they were.
        var moved = [Double](repeating: 0, count: height), still = 0
        for group in groups {
            for (row, key) in group.after.enumerated() {
                guard let key else { continue }
                // Pinned, or a pattern that repeats at this very distance.
                guard group.before[row] != key else { still += 1; continue }
                let places = group.placesBefore[key] ?? 0, weight = 1 / Double(max(1, places))
                moved[row] += weight
                guard places > 0, places <= Self.maximumPlaces else { continue }
                for other in group.rows[key] ?? [] where limits.contains(other - row) {
                    votes[other - row - limits.lowerBound] += weight
                    found[other - row - limits.lowerBound] += 1
                    if places == 1, group.placesAfter[key] == 1 { unique[other - row - limits.lowerBound] += 1 }
                }
            }
        }
        let ranked = votes.indices.filter { votes[$0] >= Self.minimumVotes }.sorted { votes[$0] > votes[$1] }
        shifts = ranked.prefix(Self.maximumShifts).map { $0 + limits.lowerBound }
        // Summed up to each row: a shift accounts only for the rows both
        // frames show.
        var sums = [0.0]
        for value in moved { sums.append(sums[sums.count - 1] + value) }
        // By share, not by votes: in a list of near-identical entries a wrong
        // shift that leaves more rows in both frames collects more of them.
        let shares = ranked.filter { votes[$0] >= Self.certainVotes && $0 + limits.lowerBound != 0 }
            .map { index -> (shift: Int, share: Double, index: Int) in
                let shift = index + limits.lowerBound
                let rows = Self.shared(shift, height: height), all = sums[rows.upperBound] - sums[rows.lowerBound]
                return (shift, all > 0 ? votes[index] / all : 0, index)
            }.sorted { $0.share > $1.share }
        func tellsApart(_ index: Int) -> Bool { unique[index] >= Self.minimumUnique }
        guard let best = shares.first(where: { tellsApart($0.index) }), best.share >= Self.certainShare,
              // Something scrolling by itself in a page at rest isn't the page.
              found[best.index] > still,
              // The next best leaves clearly more unexplained. Beside the right
              // shift much still fits, but no more than there. In a list, a few
              // rows that every entry has fit at the wrong entry too: that says
              // nothing against a place where all fits, numbers included.
              shares.allSatisfy({ other in
                  if other.shift == best.shift || (best.share >= 0.95 && !tellsApart(other.index)) { return true }
                  return abs(other.shift - best.shift) <= Self.neighbours ? other.share <= best.share
                      : 1 - other.share >= 2 * (1 - best.share) + 0.03
              }) else {
            certain = nil
            return
        }
        certain = best.shift
    }

    /// Rows of the current frame that the previous one shows too, at `shift`.
    private static func shared(_ shift: Int, height: Int) -> Range<Int> {
        let first = min(height, max(0, -shift))
        return first..<max(first, min(height, height - shift))
    }

    /// The shift where nearly everything that moved is at least similar, half a
    /// row off included, when only one does. Slower than the votes: for frames
    /// that share no row pixel for pixel and that the matcher can't place.
    func closest(within limits: ClosedRange<Int>) -> Int? {
        let width = current.width, height = current.height
        var pieces: [(columns: Range<Int>, row: Int)] = []
        for group in groups {
            for row in 0..<height where group.after[row] != nil && group.before[row] != group.after[row] { pieces.append((group.columns, row)) }
        }
        let step = max(1, pieces.count / 160)
        pieces = stride(from: 0, to: pieces.count, by: step).map { pieces[$0] }
        var fits: [(shift: Int, share: Double)] = []
        current.values.withUnsafeBufferPointer { current in
            previous.values.withUnsafeBufferPointer { previous in
                let limit = pieces.map { piece in
                    piece.columns.reduce(Float(0)) { $0 + abs(current[piece.row * width + $1]) } * 0.4
                }
                for shift in limits {
                    var compared = 0, similar = 0
                    for (index, piece) in pieces.enumerated() where piece.row + shift >= 0 && piece.row + shift + 1 < height {
                        let row = piece.row * width, other = (piece.row + shift) * width
                        var whole: Float = 0, between: Float = 0
                        for column in piece.columns {
                            let value = current[row + column], first = previous[other + column]
                            whole += abs(value - first)
                            between += abs(value - (first + previous[other + width + column]) / 2)
                        }
                        compared += 1
                        if min(whole, between) < limit[index] { similar += 1 }
                    }
                    if compared >= 16 { fits.append((shift, Double(similar) / Double(compared))) }
                }
            }
        }
        guard let best = fits.max(by: { $0.share < $1.share }), best.share >= Self.closeShare,
              fits.allSatisfy({ abs($0.shift - best.shift) <= Self.neighbours || 1 - $0.share >= 2 * (1 - best.share) + 0.03 }) else { return nil }
        return best.shift
    }

    /// What speaks for `shift`, where 0 is judged by what stayed instead of
    /// what moved. `level` is how much the frame holds.
    func evidence(at shift: Int, level: Float) -> Evidence {
        let exact = evidence(at: shift, level: level, toward: 0)
        guard !exact.isCertain, exact.similar < 0.9 else { return exact }
        // Some apps scroll by fractions of a pixel and draw the text anew
        // there: half a row off, each row is a mix of two of the frame before.
        return [-1, 1].reduce(exact) { best, direction in
            let between = evidence(at: shift, level: level, toward: direction)
            guard between.similar > best.similar else { return best }
            var best = best
            (best.similar, best.uniqueSimilar, best.isClose) = (between.similar, between.uniqueSimilar, best.isClose || between.isClose)
            return best
        }
    }

    /// - Parameter direction: compares with the rows halfway to the next one
    ///   this way, or with the rows themselves when 0.
    private func evidence(at shift: Int, level: Float, toward direction: Int) -> Evidence {
        var result = Evidence(isCertain: shift == certain, stays: shift == 0)
        let width = current.width, height = current.height
        let rows = Self.shared(shift, height: height)
        var all = 0.0, exact = 0.0, similar = 0.0, sum: Float = 0
        for group in groups {
            for row in rows {
                let other = (row + shift) * width, next = min(height - 1, max(0, row + shift + direction)) * width
                var difference: Float = 0, detail: Float = 0
                for column in group.columns {
                    let value = current.values[row * width + column]
                    difference += abs(value - (previous.values[other + column] + previous.values[next + column]) / 2)
                    detail += abs(value)
                }
                sum += difference
                guard let key = group.after[row], shift == 0 || group.before[row] != key else { continue }
                let before = group.placesBefore[key] ?? 0, now = group.placesAfter[key] ?? 1
                let weight = 1 / Double(max(1, before, now)), isFound = group.before[row + shift] == key
                all += weight
                if isFound { exact += weight }
                if difference < 0.4 * detail { similar += weight }
                if before <= 1, now == 1 {
                    result.unique += 1
                    if isFound { result.uniqueFound += 1 }
                    if difference < 0.4 * detail { result.uniqueSimilar += 1 }
                }
            }
        }
        if all > 0 { (result.share, result.similar) = (exact / all, similar / all) }
        result.isClose = !rows.isEmpty && sum / Float(rows.count * width) <= 0.5 * level
        return result
    }
}
