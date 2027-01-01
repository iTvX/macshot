import CoreGraphics
import Foundation

/// Builds one tall image from successive frames of a scrolling region.
///
/// Each frame is aligned with the last one stitched from (`ScrollFrameMatcher`)
/// and only the rows it shows for the first time are appended, taken from just
/// above anything pinned at the bottom. What doesn't scroll appears once: a
/// header in the first frame at the top, fixed sidebars in the first frame only
/// (filled with their background below it), and a pinned bottom banner at the
/// very end. A region that changes on its own (a playing video, an animation)
/// is pasted whole from one frame once fully visible, instead of being
/// assembled from strips taken at different moments.
///
/// The image ends at the bottom of the frame on screen: scrolling back up
/// takes rows scrolled past by mistake out again. They are kept aside, so
/// coming down again brings them back without stitching them twice.
///
/// The matching and stitching rules are upstream macshot's (sw33tLie/macshot,
/// 4.5). This version keeps the page in one growable canvas, so appending a
/// strip costs the strip rather than a redraw of everything stitched so far,
/// keeps a live preview up to date incrementally, never glues frames across
/// a gap (a frame that can't be placed is set aside until the page overlaps
/// the last placed frame again), keeps sidebar fills off content that
/// scrolls, checked pixel column by pixel column, and ends the image where the
/// page was left (`ScrollPageLocator` follows fast flicks back up).
///
/// Not thread-safe: confine an instance to one queue.
nonisolated final class ScrollStitcher {

    enum Outcome: Equatable, Sendable {
        /// Nothing moved since the previous frame.
        case unchanged
        /// The content moved by `shift` rows since the previous frame, and
        /// `appendedRows` new rows were added to the page.
        case scrolled(shift: Int, appendedRows: Int)
        /// The frame couldn't be placed against the last placed frame.
        case lost
        /// The frame didn't have the session's size or pixel format.
        case rejected
        /// The next strip would pass the height limit; the image is complete.
        case limitReached
    }

    struct Configuration: Sendable {
        /// Output rows allowed. The first frame is always kept whole.
        var maximumHeight: Int
        /// Keep what doesn't scroll (pinned banners, fixed sidebars, a header)
        /// out of the strips. Off stitches every frame as captured.
        var handlesPinnedContent: Bool
        /// Width of the live preview in pixels; 0 for none.
        var previewWidth: Int
    }

    let width: Int
    let frameHeight: Int
    let colorSpace: CGColorSpace
    private let configuration: Configuration
    private var handlesPinnedContent: Bool { configuration.handlesPinnedContent }

    private let canvas: ScrollCanvas
    private let preview: ScrollPreviewBuffer?
    /// Canvas rows changed since the preview was last brought up to date.
    private var previewDirty: Range<Int>?

    private(set) var appendedStrips = 0
    /// Set while frames keep failing to line up with the last placed one.
    private(set) var isLost = false
    private(set) var isComplete = false

    /// Rows of the finished image if the capture ended now, including the
    /// held-back banner.
    var outputHeight: Int { endRow + bottomRows }

    /// Height of the part of the frame that scrolls: below the band at the top
    /// that doesn't follow the scroll (a sticky header, a navbar) and above
    /// the held-back bottom.
    var scrollingHeight: Int { max(1, frameHeight - bottomRows - topBand) }

    private var reference: CGImage
    private var referenceSamples: ScrollFrameMatcher.Samples?
    /// The latest frame at the furthest point: its row (height - bottomRows)
    /// is the canvas's bottom, so an image that ends there gets its held-back
    /// bottom from it. Not the reference, which moves on without an append:
    /// to a frame that didn't fit under the height limit (its bottom skipped
    /// that step: Wikipedia lost 146 rows just above the end), or one
    /// scrolled back up.
    private var placedFrame: CGImage
    /// The image row its top sits at.
    private var placedTop = 0

    // Fixed by the first downward match, so every strip lines up.
    private var geometryDecided = false
    private var bottomRows = 0
    /// A larger pinned bottom seen in the previous pair; adopted when the next
    /// pair agrees (a consent panel can settle after the first frames).
    private var pendingBottomRows = 0
    /// Height of the first frame in the image; repairs never reach into it.
    private var firstFrameRows: Int
    /// Regions that change on their own (videos, animations), in image
    /// coordinates (top-left origin). Grown as more of a video is seen, and
    /// pasted whole from the latest frame that shows them completely.
    private var dynamicRegions: [CGRect] = []
    /// Per pixel column, a running vote between "a fixed sidebar" (positive)
    /// and "content that scrolls" (negative). One frame pair can misjudge a
    /// column; the history decides.
    private var sideScores: [Float] = []
    /// The first frame as captured, and the pixel columns where pastes landed
    /// in its rows. A region pasted there before its columns were known to be
    /// a sidebar is put back as first seen once they are.
    private let firstFrame: CGImage
    private var pastedFirstFrameColumns: [Range<Int>] = []
    /// Where the mouse pointer was appended with a strip (image coordinates).
    /// The page scrolls out from under the pointer, so a later frame shows
    /// that content uncovered and it is copied over the pointer from there.
    private var pointerHoles: [CGRect] = []
    private var firstFramePointerChecked = false
    /// Strips that end in rows the page hadn't drawn yet.
    private var lateRows = ScrollLateRows()

    /// Rows scrolled back up that must come down again before anything new.
    /// While there are any, the image ends that far above the canvas's bottom.
    private var rowsToRevisit = 0
    /// Pixel columns that scrolled in the latest pair.
    private var contentColumns = 0..<0
    private var lastShift = 0
    /// Frames compared with the current reference so far: the expected shift
    /// grows with them while small moves accumulate or frames fail to match.
    private var framesSinceReference = 0
    private var consecutiveFailures = 0
    /// Offset of the previous frame from the current reference, so each
    /// outcome reports the movement since the previous frame.
    private var previousOffset = 0
    /// Rows at the top that didn't follow the scroll in the latest match.
    private var topBand = 0
    /// Rows of a sticky header, which every pair sees. One pair may take the
    /// rows down to a playing video for one.
    private var headerRows: Int?
    /// The page has shown the same pixels again when it scrolled, so a frame
    /// that shows none of them again isn't one of its next.
    private var repeatsExactly = false
    /// The latest frame that moved too little to become the reference. Kept
    /// so a capture that ends on a small final scroll still ends there.
    private var tail: (frame: CGImage, pointer: CGRect?)?

    /// The expected shift stops growing after this many frames without a
    /// placed strip.
    static let hintGrowthLimit = 8
    /// Failures in a row before the session counts as lost: one unmatched
    /// frame (an animation, a blank stretch) usually resolves on the next.
    static let lostAfterFailures = 2

    /// `firstFrame` must be 8-bit, 32-bit-per-pixel RGB, like every frame that
    /// follows; the engine hands over frames in `ScrollFrameAnalyzer.bitmapInfo`.
    init?(firstFrame: CGImage, configuration: Configuration) {
        guard firstFrame.width > 0, firstFrame.height > 0,
              let samples = ScrollFrameMatcher.samples(of: firstFrame) else { return nil }
        width = firstFrame.width
        frameHeight = firstFrame.height
        colorSpace = ScrollFrameAnalyzer.workingColorSpace(for: firstFrame)
        self.configuration = configuration
        self.firstFrame = firstFrame
        firstFrameRows = firstFrame.height
        reference = firstFrame
        placedFrame = firstFrame
        referenceSamples = samples
        canvas = ScrollCanvas(width: firstFrame.width, colorSpace: colorSpace)
        preview = configuration.previewWidth > 0
            ? ScrollPreviewBuffer(sourceWidth: firstFrame.width, width: configuration.previewWidth, colorSpace: colorSpace)
            : nil
        guard draw(firstFrame, at: CGRect(x: 0, y: 0, width: width, height: frameHeight)) else { return nil }
    }

    /// Places `frame` and appends whatever part of it is new.
    /// - Parameter pointer: where the mouse pointer is in `frame` (pixels,
    ///   top-left origin), if it may show in the frames. It stays put while the
    ///   page scrolls under it, so it looks like a small changing region; it
    ///   must not be pasted into the image as one.
    /// - Parameter scrollingBack: the user is scrolling up, so a jump back is
    ///   what it looks like. Frame pairs alone can't tell: going down, one
    ///   comes from look-alike content and is refused.
    /// - Parameter onlyIfRecognised: nobody saw how the page got here (the
    ///   last look at Stop, after a key press moved it). Set the frame aside,
    ///   changing nothing, unless the page stitched so far shows where it is.
    @discardableResult
    func process(_ frame: CGImage, pointer: CGRect? = nil, scrollingBack: Bool = false,
                 onlyIfRecognised: Bool = false) -> Outcome {
        guard !isComplete else { return .limitReached }
        guard frame.width == width, frame.height == frameHeight else { return .rejected }
        return add(frame, pointer: pointer, force: false, scrollingBack: scrollingBack, onlyIfRecognised: onlyIfRecognised)
    }

    private func add(_ frame: CGImage, pointer: CGRect?, force: Bool, scrollingBack: Bool = false,
                     onlyIfRecognised: Bool = false) -> Outcome {
        guard let referenceSamples, let samples = ScrollFrameMatcher.samples(of: frame),
              samples.columns == referenceSamples.columns else { return .rejected }
        // Over rows already in the image, those rows say where the frame is;
        // a frame pair alone takes look-alike content for it too easily.
        let isRevisiting = scrollingBack || onlyIfRecognised || rowsToRevisit > 0
        let locator = isRevisiting ? locator(for: frame) : nil
        let located = locator?.top(share: 0.4, exactly: onlyIfRecognised)
        if onlyIfRecognised, located == nil { return .lost }

        let position = referenceTop + previousOffset
        // Coming down past the furthest point, go on from the frame there: the
        // reference is further up, and may share too little with this one.
        var start = (frame: reference, samples: referenceSamples, top: referenceTop)
        if let located, located > placedTop, start.top < placedTop,
           let placedSamples = ScrollFrameMatcher.samples(of: placedFrame) {
            start = (placedFrame, placedSamples, placedTop)
        }
        framesSinceReference += 1
        let hint = located.map { $0 - start.top }
            ?? (lastShift > 0 ? lastShift * min(framesSinceReference, Self.hintGrowthLimit) : lastShift)
        var found = ScrollFrameMatcher.match(previous: start.samples, current: samples,
                                             hint: hint, pinnedBottom: bottomRows)
        if let located {
            let difference = found.map { abs(start.top + $0.shift - located) }
            if located <= furthestTop {
                if difference != 0 { return place(frame, samples: samples, at: located) }
            } else if difference ?? .max > 1 {
                found = nil
            }
        } else if isRevisiting, let match = found, !isBorneOut(match, from: start.top, by: locator) {
            found = nil
        }
        // Nor is anything new added on looks alone, least of all after a jump or
        // while it isn't known where the page is.
        if let match = found, !isRevisiting || start.top + match.shift > furthestTop, let evidence = match.evidence,
           evidence.isLookAlike(repeatingExactly: repeatsExactly,
                                isFarAhead: isLost || (hint > 0 && match.shift > 2 * hint + frameHeight / 6)) { found = nil }
        if let match = found, match.shift > 0 {
            // More came in than the frame shows above what is pinned: rows
            // went by under it that no frame has.
            let new = start.top + match.shift - furthestTop
            if new > frameHeight - (geometryDecided ? bottomRows : pinnedBottom(match)) { found = nil }
        }
        guard let match = found else {
            // Keep the reference: a transient mismatch usually resolves on a
            // later frame, and the page is never continued across a gap.
            consecutiveFailures += 1
            isLost = consecutiveFailures >= Self.lostAfterFailures
            return .lost
        }
        consecutiveFailures = 0
        isLost = false
        if let evidence = match.evidence, match.shift != 0 {
            repeatsExactly = evidence.isCertain || (repeatsExactly && evidence.findsUniquePieces(oneIn: 20))
        }
        drawLateRows(from: frame, top: start.top + match.shift, pointer: pointer)
        if start.top != referenceTop {
            reference = start.frame
            self.referenceSamples = start.samples
            rowsToRevisit = furthestTop - start.top
            framesSinceReference = 1
        }
        let moved = start.top + match.shift - position
        if match.shift == 0 {
            previousOffset = 0
            tail = nil
            return moved == 0 ? .unchanged : .scrolled(shift: moved, appendedRows: 0)
        }
        // Let small moves accumulate against the same reference: fewer seams,
        // and one exact large shift beats many small ones.
        guard force || abs(match.shift) >= max(6, frame.height / 24) else {
            previousOffset = match.shift
            tail = (frame, pointer)
            return .scrolled(shift: moved, appendedRows: 0)
        }
        tail = nil
        previousOffset = 0

        lastShift = match.shift / max(1, framesSinceReference)
        if match.shift > 0, lastShift == 0 { lastShift = 1 }
        let previousFrame = reference
        reference = frame
        self.referenceSamples = samples
        framesSinceReference = 0
        if !match.followingRows.isEmpty {
            topBand = match.followingRows.lowerBound
            headerRows = min(headerRows ?? topBand, topBand)
        }
        if !match.bandPixels.isEmpty, match.shift > 0 || !geometryDecided { contentColumns = match.bandPixels }
        if match.shift < 0 {
            rowsToRevisit += -match.shift
            return .scrolled(shift: moved, appendedRows: 0)
        }
        var grown = 0
        if !geometryDecided { decideGeometry(match) } else { grown = pinnedGrowth(match) }
        let revisited = min(rowsToRevisit, match.shift)
        rowsToRevisit -= revisited
        let newRows = min(match.shift - revisited, frame.height - bottomRows)
        guard newRows > 0 else {
            if grown > 0 { rowsToRevisit += grown - bottomRows; bottomRows = grown }
            if rowsToRevisit == 0 { (placedFrame, placedTop) = (frame, furthestTop) }
            return .scrolled(shift: moved, appendedRows: 0)
        }
        guard canvas.rows + newRows + bottomRows <= configuration.maximumHeight else {
            isComplete = true
            return .limitReached
        }
        let stripRows = (frame.height - bottomRows - newRows)..<(frame.height - bottomRows)
        let fill = handlesPinnedContent ? sideFill(for: match, width: frame.width, frameHeight: frame.height)
            : (judged: [], carried: [])
        let pixels = fill.judged.isEmpty && fill.carried.isEmpty ? nil
            : ScrollPixels(frame).flatMap { current in ScrollPixels(previousFrame).map { (current, $0) } }
        let sides = handlesPinnedContent ? (fill.judged
            // Under a tall pinned panel sides are misjudged more easily; there,
            // fill only what stayed put. A side moving at its own rate (x.com's
            // right column catching up) must still be filled, as it is
            // elsewhere.
            .flatMap { columns in
                bottomRows * 2 > frame.height && !match.divergentSides.contains(where: { $0.overlaps(columns) })
                    ? Self.staticColumns(columns, rows: stripRows, frame: frame, previous: previousFrame) : [columns]
            }
            // A long-standing sidebar this pair missed is filled only if the
            // strip stayed put across it; content scrolling into those
            // columns (a footer once the sidebar ends, GitHub's file tree
            // growing) moved, and a partial fill would cut through its text.
            + fill.carried.filter { columns in
                // Under a tall panel, only a whole sidebar (Stack Overflow's
                // right column sticking at its end), never a sliver such as
                // a code box's edge, whose border column is still too.
                guard bottomRows * 2 <= frame.height || columns.count * 8 >= frame.width else { return false }
                let still = Self.staticColumns(columns, rows: stripRows, frame: frame, previous: previousFrame)
                return still.reduce(0) { $0 + $1.count } * 10 >= columns.count * 9
            })
            .compactMap { columns in
                pixels.map { Self.withoutScrolledContent(columns, beside: match.bandPixels, frame: $0.0, previous: $0.1,
                                                         shift: match.shift, rows: match.followingRows) } ?? columns
            }
            .compactMap { columns in
                Self.backgroundColor(of: frame, columns: columns, rows: 0..<(frame.height - bottomRows)).map { (columns, $0) }
            } : []
        // After this append, the frame's row (height - bottomRows) is the bottom
        // of the image, which places every visible row of the frame. Pasting
        // needs that exact mapping, so skip it while revisiting.
        let frameBottom = frame.height - bottomRows
        let frameTop = canvas.rows + newRows - frameBottom
        var pastes: [CGRect] = [], patches: [CGRect] = []
        if revisited == 0 {
            // A change inside a sidebar that has stayed put (Wikipedia's
            // contents moving its highlight) is not a video in the page: a
            // region there would be pasted into the content further down.
            func mostlySticky(_ rect: CGRect) -> Bool {
                let low = max(0, Int(rect.minX)), high = min(sideScores.count, Int(rect.maxX.rounded(.up)))
                guard high > low else { return false }
                return sideScores[low..<high].filter { $0 > 0.2 }.count * 2 >= high - low
            }
            for rect in match.dynamicRects where rect.maxY <= CGFloat(frameBottom)
                && !mostlySticky(rect)
                && !(pointer.map { rect.intersects($0) && rect.width * rect.height < 4 * $0.width * $0.height } ?? false) {
                trackRegion(rect.offsetBy(dx: 0, dy: CGFloat(frameTop)))
            }
            // Never in the top eighth of the frame either: a translucent navbar
            // over a dark page can match by chance, so it isn't always in the
            // detected edge band, and a paste there drops it mid-image.
            let topGuard = max(match.followingRows.lowerBound, frameBottom / 8)
            let following = Self.clampedRows(topGuard, min(match.followingRows.upperBound, frameBottom))
            pastes = dynamicRegions.compactMap { region in
                let inFrame = region.offsetBy(dx: 0, dy: CGFloat(-frameTop))
                guard following.contains(inFrame.minY), following.contains(inFrame.maxY),
                      // Never a region holding the pointer: it would be stamped
                      // into the image again at every paste.
                      !(pointer.map { inFrame.intersects($0) } ?? false),
                      // Never into columns this strip treats as a fixed sidebar.
                      !match.fixedSides.contains(where: { CGFloat($0.lowerBound) < inFrame.maxX && CGFloat($0.upperBound) > inFrame.minX }),
                      !sides.contains(where: { CGFloat($0.0.lowerBound) < inFrame.maxX && CGFloat($0.0.upperBound) > inFrame.minX }),
                      !mostlySticky(inFrame)
                else { return nil }
                return inFrame
            }
        }
        if revisited == 0 {
            // Only over content that scrolls: a patch copies the frame at the
            // content's new position, which for a sidebar is something else.
            func recordHole(_ hit: CGRect, imageTop: Int) {
                guard !hit.isNull, hit.height >= 1 else { return }
                let band = match.bandPixels
                let low = max(Int(hit.minX), band.lowerBound), high = min(Int(hit.maxX.rounded(.up)), band.upperBound)
                guard low < high else { return }
                var segments = [low..<high]
                for side in sides.map(\.0) + match.fixedSides {
                    segments = segments.flatMap { segment -> [Range<Int>] in
                        guard segment.overlaps(side) else { return [segment] }
                        return [segment.lowerBound..<max(segment.lowerBound, side.lowerBound),
                                min(segment.upperBound, side.upperBound)..<segment.upperBound].filter { !$0.isEmpty }
                    }
                }
                for segment in segments {
                    pointerHoles.append(CGRect(x: CGFloat(segment.lowerBound), y: hit.minY + CGFloat(imageTop),
                                               width: CGFloat(segment.count), height: hit.height))
                }
            }
            // The first frame shows the pointer too.
            if !firstFramePointerChecked {
                firstFramePointerChecked = true
                if let pointer {
                    recordHole(pointer.intersection(CGRect(x: 0, y: 0, width: frame.width, height: firstFrameRows)), imageTop: 0)
                }
            }
            let usable = Self.clampedRows(max(frameBottom / 8, match.followingRows.lowerBound),
                                          min(frameBottom - newRows, match.followingRows.upperBound))
            pointerHoles.removeAll { hole in
                let inFrame = hole.offsetBy(dx: 0, dy: CGFloat(-frameTop))
                guard usable.contains(inFrame.minY), usable.contains(inFrame.maxY),
                      !(pointer.map { inFrame.intersects($0) } ?? false) else { return false }
                patches.append(inFrame)
                return true
            }
            if let pointer {
                recordHole(pointer.intersection(CGRect(x: 0, y: frameBottom - newRows, width: frame.width, height: newRows)),
                           imageTop: frameTop)
            }
        }
        guard append(rows: stripRows, sides: sides, pastes: pastes, patches: patches, pointer: pointer,
                     from: frame, frameBottom: frameBottom,
                     followingRows: Self.clampedRange(max(frameBottom / 8, match.followingRows.lowerBound),
                                                      min(frameBottom, match.followingRows.upperBound))) else {
            // Out of memory for the page: keep what was stitched.
            isComplete = true
            return .limitReached
        }
        appendedStrips += 1
        (placedFrame, placedTop) = (frame, frameTop)
        lateRows.appended((canvas.rows - newRows)..<canvas.rows, to: canvas, columns: sampledContentColumns)
        for paste in pastes where CGFloat(frameTop) + paste.minY < CGFloat(firstFrameRows) {
            pastedFirstFrameColumns.append(Self.clampedRange(max(0, Int(paste.minX)), min(frame.width, Int(paste.maxX.rounded(.up)))))
        }
        restoreFirstFrameSidebars()
        if grown > 0 {
            if revisited == 0 {
                repairAfterGrowth(to: grown, frame: frame, match: match, sides: sides)
            } else {
                rowsToRevisit += grown - bottomRows
                bottomRows = grown
            }
        }
        return .scrolled(shift: moved, appendedRows: newRows)
    }

    // MARK: - Scrolling back

    /// Where the reference's top is in the image: how far the page is scrolled.
    private var referenceTop: Int { furthestTop - rowsToRevisit }
    private var furthestTop: Int { canvas.rows - (frameHeight - bottomRows) }

    /// Where the image ends in the canvas, above the held-back bottom: at the
    /// frame on screen, and never above the first frame's own end.
    private var endRow: Int {
        min(canvas.rows, max(frameHeight - bottomRows, canvas.rows - rowsToRevisit + previousOffset))
    }

    /// The frame whose row (height - bottomRows) is at `endRow`.
    private var endFrame: CGImage {
        if endRow <= frameHeight - bottomRows { return firstFrame }
        // Complete: the reference didn't fit. Moved on past the furthest
        // point: those rows aren't in the canvas yet.
        if isComplete || previousOffset > rowsToRevisit { return placedFrame }
        return tail?.frame ?? reference
    }

    /// The pixel columns that tell where a frame is: those that scroll, but
    /// not the outermost, where a scroll bar runs.
    private func tellingColumns(_ columns: Range<Int>) -> [Int] {
        let inset = max(1, columns.count / 32)
        return columns.dropFirst(inset).dropLast(inset).filter { sideScores.count != width || sideScores[$0] <= 0.2 }
    }

    /// Finds `frame` among the rows already stitched, or past `furthestTop`
    /// when it also shows rows that aren't.
    private func locator(for frame: CGImage) -> ScrollPageLocator? {
        guard !contentColumns.isEmpty, let pixels = ScrollPixels(frame) else { return nil }
        let rows = Self.clampedRange(headerRows ?? 0, frameHeight - bottomRows)
        return ScrollPageLocator(frame: pixels, rows: rows, columns: tellingColumns(contentColumns), in: canvas,
                                 lowest: furthestTop + rows.count * 3 / 4)
    }

    /// Whether the rows already stitched agree with `match`, measured from a
    /// frame whose top is at `start`, for a frame that fits in no single place.
    private func isBorneOut(_ match: ScrollFrameMatcher.Match, from start: Int, by locator: ScrollPageLocator?) -> Bool {
        // A short step is believable with less, but only from the frame just
        // before: once frames went unplaced, it says nothing about this one.
        let follows = consecutiveFailures == 0
        if follows, match.shift == 0 { return true }
        // Across a thin overlap the pair can be a few rows off in a picture.
        guard follows || abs(match.shift) <= frameHeight / 2 else { return false }
        guard let share = locator?.agreement(at: start + match.shift) else {
            return follows && abs(match.shift) <= frameHeight / 3
        }
        // A playing video, which can fill half the frame, differs wherever it
        // is; look-alike rows, which count by how rare they are, agree less
        // than that leaves.
        return share >= (follows && abs(match.shift) <= frameHeight / 3 ? 0.2 : 0.7)
    }

    /// Goes on from `frame`, which shows rows already in the canvas from `top`.
    private func place(_ frame: CGImage, samples: ScrollFrameMatcher.Samples, at top: Int) -> Outcome {
        let moved = top - (referenceTop + previousOffset)
        rowsToRevisit = furthestTop - top
        reference = frame
        referenceSamples = samples
        if rowsToRevisit == 0 { (placedFrame, placedTop) = (frame, top) }
        tail = nil
        previousOffset = 0
        framesSinceReference = 0
        lastShift = moved
        consecutiveFailures = 0
        isLost = false
        return moved == 0 ? .unchanged : .scrolled(shift: moved, appendedRows: 0)
    }

    // MARK: - Pinned content

    /// The pinned bottom turned out taller than assumed: a box that slid or
    /// faded in after the capture started left slices of itself in the strips
    /// taken while it grew. The image bottom shows frame row
    /// (height - bottomRows) of `frame`, so the rows that now sit under the box
    /// are cut off, and the recent rows above it are copied again from this
    /// frame, where that content is visible and the box isn't.
    private func repairAfterGrowth(to grown: Int, frame: CGImage, match: ScrollFrameMatcher.Match,
                                   sides: [(columns: Range<Int>, color: CGColor)]) {
        let cut = grown - bottomRows
        // Never into the first frame: it holds the header and sidebars as seen.
        let stripRows = canvas.rows - firstFrameRows
        guard cut > 0, stripRows > cut else {
            rowsToRevisit += max(0, cut)
            bottomRows = grown
            return
        }
        truncate(to: canvas.rows - cut)
        bottomRows = grown
        let top = max(frame.height / 8, match.followingRows.lowerBound)
        let rows = min(frame.height - grown - top, stripRows - cut)
        guard rows > 0,
              let fresh = frame.cropping(to: CGRect(x: 0, y: frame.height - grown - rows, width: frame.width, height: rows))
        else { return }
        replaceBottom(with: fresh, sides: sides)
    }

    /// Puts the first frame back where a paste reached into it, in columns
    /// that have since proved to be a sidebar.
    private func restoreFirstFrameSidebars() {
        guard !pastedFirstFrameColumns.isEmpty, sideScores.count == width else { return }
        var runs: [Range<Int>] = [], remaining: [Range<Int>] = []
        for pasted in pastedFirstFrameColumns {
            var start: Int?, kept = false
            for x in pasted.lowerBound...pasted.upperBound {
                if x < pasted.upperBound, sideScores[x] > 0.7 {
                    if start == nil { start = x }
                } else if let first = start {
                    runs.append(first..<x)
                    start = nil
                }
                if x < pasted.upperBound, sideScores[x] <= 0.7 { kept = true }
            }
            // Columns not yet decided stay pending; whole sidebar runs are done.
            if kept { remaining.append(pasted) }
        }
        pastedFirstFrameColumns = remaining
        let rows = min(firstFrameRows, firstFrame.height, canvas.rows)
        guard !runs.isEmpty, rows > 0 else { return }
        for run in runs {
            guard let piece = firstFrame.cropping(to: CGRect(x: run.lowerBound, y: 0, width: run.count, height: rows)) else { continue }
            _ = draw(piece, at: CGRect(x: run.lowerBound, y: 0, width: run.count, height: rows))
        }
    }

    /// `low..<high`, or an empty range at `low` when `high` is below it: under
    /// a tall held-back panel the frame's bottom can end above where the
    /// rows following the scroll begin.
    static func clampedRange(_ low: Int, _ high: Int) -> Range<Int> { low..<max(low, high) }

    /// `low...high` as frame rows, collapsed to `low` when `high` is below it.
    static func clampedRows(_ low: Int, _ high: Int) -> ClosedRange<CGFloat> { CGFloat(low)...CGFloat(max(low, high)) }

    /// Draws `rows` over the bottom of the image, plain-filling `sides`.
    private func replaceBottom(with rows: CGImage, sides: [(columns: Range<Int>, color: CGColor)]) {
        guard rows.width == width, canvas.rows >= rows.height else { return }
        let top = canvas.rows - rows.height
        _ = draw(rows, at: CGRect(x: 0, y: top, width: width, height: rows.height))
        for side in sides {
            fill(CGRect(x: side.columns.lowerBound, y: top, width: side.columns.count, height: rows.height), with: side.color)
        }
    }

    /// Columns to plain-fill in this strip: those this pair judges fixed,
    /// unless their recent history says they scroll (a gutter of line numbers
    /// that looked still for one pair). Every pair votes on every column, so
    /// an early misjudgement (a consent panel before it was recognised as
    /// pinned) fades instead of filling that strip for the rest of the capture.
    /// Columns the vote is unsure of are returned as `carried`, for the caller
    /// to fill only if the strip stayed put across them: one judged fixed for
    /// several pairs in a row and missed by this one (Wikipedia's sticky
    /// contents moves its highlight to the section scrolling in), or one that
    /// just turned fixed.
    private func sideFill(for match: ScrollFrameMatcher.Match, width: Int,
                          frameHeight: Int) -> (judged: [Range<Int>], carried: [Range<Int>]) {
        if sideScores.count != width { sideScores = Array(repeating: 0, count: width) }
        var fixedNow = [Bool](repeating: false, count: width)
        for range in match.fixedSides {
            for x in max(0, range.lowerBound)..<min(width, range.upperBound) { fixedNow[x] = true }
        }
        // A side that moved but not with the scroll is filled whatever its
        // history: stitched, its rows repeat (Stack Overflow's right column
        // and x.com's coming to a stop at their ends).
        var diverging = [Bool](repeating: false, count: width)
        for range in match.divergentSides {
            for x in max(0, range.lowerBound)..<min(width, range.upperBound) { diverging[x] = true }
        }
        // Under a tall pinned panel, sidebars are judged on only the top part
        // of the frame, too little to tell a sidebar from content (Stack
        // Overflow: the left edge of a code block). Then a column must be
        // judged fixed twice in a row before it is filled.
        let strict = bottomRows * 2 > frameHeight
        var fill = [Bool](repeating: false, count: width), carry = [Bool](repeating: false, count: width)
        for x in 0..<width {
            let previous = sideScores[x]
            sideScores[x] = 0.5 * previous + (fixedNow[x] ? 0.5 : -0.5)
            fill[x] = fixedNow[x] && (diverging[x] || (strict ? previous > 0.2 : previous > -0.6))
            // Long a sidebar but missed by this pair, or judged fixed now
            // against a history of scrolling: filled only where the strip
            // proves it stayed put.
            carry[x] = fixedNow[x] ? !fill[x] : (!strict && previous > 0.7)
        }
        func runs(_ flags: [Bool]) -> [Range<Int>] {
            var ranges: [Range<Int>] = []
            var start: Int?
            for x in 0...width {
                if x < width, flags[x] {
                    if start == nil { start = x }
                } else if let first = start {
                    ranges.append(first..<x)
                    start = nil
                }
            }
            return ranges
        }
        return (runs(fill), runs(carry))
    }

    /// Adds a dynamic region, merging it with any it overlaps or nearly touches.
    private func trackRegion(_ rect: CGRect) {
        var merged = rect
        var others: [CGRect] = []
        for region in dynamicRegions {
            if region.insetBy(dx: -16, dy: -16).intersects(merged) { merged = merged.union(region) } else { others.append(region) }
        }
        dynamicRegions = others + [merged]
    }

    /// The held-back bottom to grow to, when two consecutive pairs see more
    /// pinned rows than assumed; 0 otherwise. Never shrinks: a banner that
    /// disappears just costs a little of each strip.
    ///
    /// It grows to what this pair sees, with a margin: the rows that changed
    /// are measured in blocks, and a banner's soft shadow fades out above
    /// them. A banner still sliding up shows more of itself in this frame
    /// than the previous pair saw, and the repair copies this frame's rows
    /// above the new bottom back into the image: grown only as far as the
    /// previous pair saw, the banner's top went in with them, too far up for
    /// a later repair to reach (Wikipedia's donation banner, a pink band
    /// across a line of text; with a smaller margin, a band of its shadow).
    private func pinnedGrowth(_ match: ScrollFrameMatcher.Match) -> Int {
        guard handlesPinnedContent else { return 0 }
        let held = Self.heldRows(match.staticBottomRows, height: frameHeight), translucent = translucentBottomRows(match)
        let seen = max(held, translucent)
        defer { pendingBottomRows = seen > bottomRows ? seen : 0 }
        guard seen > bottomRows, pendingBottomRows > bottomRows else { return 0 }
        return min(frameHeight * 3 / 4, max(held, translucent > 0 ? translucent + max(4, frameHeight / 24) : 0))
    }

    /// Rows to hold back for a pinned bottom of `staticRows`: a little more,
    /// for the soft shadow above a floating panel. It changes with the
    /// content behind it, so it isn't detected as pinned, and left in, it
    /// cuts across the first frame and lies faintly over every strip.
    static func heldRows(_ staticRows: Int, height: Int) -> Int {
        guard staticRows > 0 else { return 0 }
        return min(height * 3 / 4, staticRows + max(4, height / 60))
    }

    /// Rows at the bottom of the frame that changed without following the
    /// scroll: a translucent bar showing the page washed out through it
    /// (macOS glass toolbars, blurred bottom bars). They aren't static, so
    /// `staticBottomRows` misses them, and stitched as content they'd leave a
    /// veiled band at the end of every strip. The rows that follow end that
    /// far above the overlap's bottom. Holding back a few rows more than
    /// needed costs nothing: they come from the final frame.
    private func translucentBottomRows(_ match: ScrollFrameMatcher.Match) -> Int {
        guard match.shift > 0, !match.followingRows.isEmpty else { return 0 }
        let gap = (frameHeight - match.shift) - match.followingRows.upperBound
        return gap > 0 ? min(gap, frameHeight / 3) : 0
    }

    private func pinnedBottom(_ match: ScrollFrameMatcher.Match) -> Int {
        guard handlesPinnedContent else { return 0 }
        return max(Self.heldRows(match.staticBottomRows, height: frameHeight), translucentBottomRows(match))
    }

    private func decideGeometry(_ match: ScrollFrameMatcher.Match) {
        geometryDecided = true
        guard handlesPinnedContent else { return }
        bottomRows = pinnedBottom(match)
        // The first frame's own banner is replaced by the final frame's at the end.
        if bottomRows > 0 {
            truncate(to: frameHeight - bottomRows)
            firstFrameRows = frameHeight - bottomRows
        }
    }

    /// The parts of `columns` that stayed put over `rows` between `previous`
    /// and `frame`. Newly revealed rows can't be compared with where the scroll
    /// came from (they weren't on screen), but in place a real sidebar is
    /// unchanged, while content that scrolled in differs. Only those columns
    /// are filled.
    static func staticColumns(_ columns: Range<Int>, rows: Range<Int>, frame: CGImage, previous: CGImage) -> [Range<Int>] {
        guard frame.width == previous.width, frame.height == previous.height, !rows.isEmpty, !columns.isEmpty,
              let a = ScrollPixels(frame), let b = ScrollPixels(previous)
        else { return [columns] }
        let step = 2, rowStep = max(1, rows.count / 48)
        var still: [Bool] = []
        for x in Swift.stride(from: columns.lowerBound, to: columns.upperBound, by: step) {
            var changed = 0, samples = 0
            for y in Swift.stride(from: rows.lowerBound, to: rows.upperBound, by: rowStep) {
                guard let p = a.luma(x: x, y: y), let q = b.luma(x: x, y: y) else { continue }
                samples += 1
                if abs(p - q) > 8 { changed += 1 }
            }
            still.append(samples == 0 || changed * 20 <= samples)   // at most 5% of samples differ
        }
        var ranges: [Range<Int>] = []
        var start: Int?
        for (index, isStill) in (still + [false]).enumerated() {
            let x = columns.lowerBound + index * step
            if isStill, start == nil { start = x }
            if !isStill, let first = start {
                ranges.append(first..<min(columns.upperBound, x))
                start = nil
            }
        }
        return ranges.filter { $0.count >= 2 }
    }

    /// `columns` without the pixel columns at its end facing `band` (the
    /// columns that scroll) that hold page content: detail that followed the
    /// scroll from `previous` to `frame` over `rows` (frame rows that follow
    /// it). A side is measured on sampled columns, and one moving at its own
    /// rate on coarse groups of the columns with detail; those skip a blank
    /// gutter, so the side's group can take in the first columns of the
    /// content beside it. Filled, every line of the strip lost its first
    /// letters (Wikipedia's contents scrolling itself beside the article,
    /// with the selection cutting into the contents). Blank columns stay in
    /// the fill, and the walk in from that end stops at the side itself:
    /// detail that doesn't follow the scroll, whether it stayed put or moved
    /// at its own rate. Nil when nothing but content and blank columns remains.
    ///
    /// Columns are judged only on the rows where the content beside the side
    /// lines up with the scroll as a whole, compared more strictly than the
    /// columns themselves. The matcher's following rows can take in rows
    /// that came out from under a bar pinned to the bottom, which line up in
    /// no column; counted, they made the content look like a side, and the
    /// fill wiped up to 400 pixels of every line (a selection reaching past
    /// the screen's bottom edge, whose missing rows stay put like a bar;
    /// Wikipedia's donation banner, whose pink differs from the white
    /// between lines by less than 24).
    static func withoutScrolledContent(_ columns: Range<Int>, beside band: Range<Int>, frame: ScrollPixels,
                                       previous: ScrollPixels, shift: Int, rows: Range<Int>) -> Range<Int>? {
        let span = max(0, rows.lowerBound)..<min(rows.upperBound, frame.height - shift, previous.height - shift)
        guard shift > 0, span.count >= 8, frame.width == previous.width, !columns.isEmpty, !band.isEmpty
        else { return columns }
        var low = max(0, columns.lowerBound), high = min(frame.width, columns.upperBound)
        let middle = (band.lowerBound + band.upperBound) / 2
        // The content beside the side: the band's columns on that side of it.
        let beside = high <= middle ? high..<max(high, band.upperBound)
            : low >= middle ? band.lowerBound..<min(low, band.upperBound) : 0..<0
        let probes = Array(stride(from: beside.lowerBound, to: beside.upperBound, by: max(1, beside.count / 96)))
        guard !probes.isEmpty else { return columns }
        let rows = span.filter { y in
            var missed = 0, compared = 0
            for x in probes {
                guard let value = frame.luma(x: x, y: y), let scrolled = previous.luma(x: x, y: y + shift) else { continue }
                // Content that follows lines up exactly; a light banner
                // differs from the white between lines by less than 24.
                if abs(value - scrolled) > 12 { missed += 1 }
                compared += 1
            }
            return compared > 0 && missed * 20 <= compared
        }
        guard rows.count >= 8 else { return columns }
        enum Kind { case blank, content, side }
        func kind(_ x: Int) -> Kind {
            // Rows that differ clearly, moved with the scroll and in place.
            var low = 255, high = 0, missedScrolled = 0, missedUnmoved = 0, compared = 0
            for y in rows {
                guard let value = frame.luma(x: x, y: y), let scrolled = previous.luma(x: x, y: y + shift),
                      let unmoved = previous.luma(x: x, y: y) else { continue }
                low = min(low, value); high = max(high, value)
                if abs(value - scrolled) > 24 { missedScrolled += 1 }
                if abs(value - unmoved) > 24 { missedUnmoved += 1 }
                compared += 1
            }
            guard high - low >= 24 else { return .blank }
            // Content lines up with the scroll all but exactly. A side moving
            // at its own rate lines up with neither (Reddit's right column
            // sliding up to stick, beside a banner that scrolled away).
            return missedScrolled * 100 <= compared && missedUnmoved >= max(3, missedScrolled * 8) ? .content : .side
        }
        // Only the end facing the content can reach into it. The far end
        // can't, and it may hold content that repeats at the very offset the
        // side moved by (evenly spaced rows), which would line up by chance.
        if high <= middle {
            var x = high - 1
            while x >= low {
                let found = kind(x)
                if found == .side { break }
                if found == .content { high = x }
                x -= 1
            }
        } else if low >= middle {
            var x = low
            while x < high {
                let found = kind(x)
                if found == .side { break }
                if found == .content { low = x + 1 }
                x += 1
            }
        }
        return high > low ? low..<high : nil
    }

    /// The most common colour in `columns` of `image`: a sidebar's background.
    /// Colours are bucketed to find the mode, then averaged within it so a
    /// plain white or black background is reproduced exactly.
    static func backgroundColor(of image: CGImage, columns: Range<Int>, rows: Range<Int>? = nil) -> CGColor? {
        guard let frame = ScrollPixels(image), !columns.isEmpty else { return nil }
        let rows = rows.flatMap { $0.isEmpty ? nil : $0 } ?? 0..<image.height
        var buckets: [Int: (count: Int, red: Int, green: Int, blue: Int)] = [:]
        let columnStep = max(1, columns.count / 24), rowStep = max(1, rows.count / 64)
        for y in stride(from: rows.lowerBound, to: rows.upperBound, by: rowStep) {
            for x in stride(from: columns.lowerBound, to: min(columns.upperBound, image.width), by: columnStep) {
                guard let offset = frame.offset(x: x, y: y) else { continue }
                let red = Int(frame.bytes[offset + frame.redOffset])
                let green = Int(frame.bytes[offset + frame.greenOffset])
                let blue = Int(frame.bytes[offset + frame.blueOffset])
                let key = ((red >> 3) << 10) | ((green >> 3) << 5) | (blue >> 3)
                let sum = buckets[key] ?? (0, 0, 0, 0)
                buckets[key] = (sum.count + 1, sum.red + red, sum.green + green, sum.blue + blue)
            }
        }
        guard let mode = buckets.values.max(by: { $0.count < $1.count }) else { return nil }
        // The canvas holds the frames' own colour values, so the fill must be
        // in the same space rather than converted from sRGB.
        let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let components = [mode.red, mode.green, mode.blue].map {
            CGFloat((Double($0) / Double(mode.count)).rounded()) / 255
        } + [1]
        return CGColor(colorSpace: space, components: components)
    }

    // MARK: - Strips

    /// Appends `rows` of `frame`, plain-filling fixed `sides` in it, then
    /// pastes the `pastes` rectangles of `frame` over the image where the
    /// frame row `frameBottom` lands at the new bottom. A paste is first grown
    /// until the rows and columns around it match the image (a real video sits
    /// in content that already lines up); anything that can't be closed off
    /// that way (content moving at another rate) isn't pasted.
    private func append(rows: Range<Int>, sides: [(columns: Range<Int>, color: CGColor)],
                        pastes: [CGRect], patches: [CGRect], pointer: CGRect?,
                        from frame: CGImage, frameBottom: Int, followingRows: Range<Int>) -> Bool {
        guard let strip = frame.cropping(to: CGRect(x: 0, y: rows.lowerBound, width: width, height: rows.count)),
              draw(strip, at: CGRect(x: 0, y: canvas.rows, width: width, height: rows.count)) else { return false }
        let totalHeight = canvas.rows
        for side in sides {
            fill(CGRect(x: side.columns.lowerBound, y: totalHeight - rows.count, width: side.columns.count,
                        height: rows.count), with: side.color)
        }
        // Frame row r sits at image row (totalHeight - frameBottom + r).
        let frameTop = totalHeight - frameBottom
        if !pastes.isEmpty, frameTop >= 0, let pixels = ScrollPixels(frame) {
            /// Mean difference between the frame and the image over a band of
            /// frame rows/columns, or nil if it falls outside both.
            func mismatch(rows: Range<Int>, columns: Range<Int>) -> Bool? {
                let rowStep = max(1, rows.count / 8), columnStep = max(1, columns.count / 64)
                var difference = 0, samples = 0
                for row in Swift.stride(from: rows.lowerBound, to: rows.upperBound, by: rowStep) {
                    guard row >= 0, row < frameBottom, frameTop + row < totalHeight else { continue }
                    for x in Swift.stride(from: columns.lowerBound, to: columns.upperBound, by: columnStep)
                        where x >= 0 && x < width {
                        guard let value = pixels.luma(x: x, y: row),
                              let existing = canvas.luma(row: frameTop + row, x: x) else { continue }
                        difference += abs(value - existing)
                        samples += 1
                    }
                }
                guard samples >= 8 else { return nil }
                return difference > samples * 3
            }
            /// Whether a band of frame rows holds text or edges, not plain colour.
            func hasDetail(rows: Range<Int>, columns: Range<Int>) -> Bool {
                let columnStep = max(1, columns.count / 96)
                for row in rows where row >= 0 && row < frameBottom {
                    var low = 255, high = 0
                    for x in Swift.stride(from: columns.lowerBound, to: columns.upperBound, by: columnStep) {
                        guard let value = pixels.luma(x: x, y: row) else { continue }
                        low = min(low, value); high = max(high, value)
                    }
                    if high - low > 40 { return true }
                }
                return false
            }
            /// Grows `rect` until the rows and columns just outside it match the
            /// image: a region seen only partly changing (a slow talking-head
            /// video) is widened to the whole video. Nil if that takes more than
            /// `limit` in any direction, or leaves the frame's following rows.
            func consistentRegion(_ rect: CGRect, following: Range<Int>) -> CGRect? {
                var top = Int(rect.minY), bottom = Int(rect.maxY), left = Int(rect.minX), right = Int(rect.maxX)
                // Up to half the frame each way: a portrait video can be most
                // of the frame tall, while only part of it changed.
                let limit = max(480, frameBottom / 2), step = 8, band = 6
                let start = (top, bottom, left, right)
                for _ in 0..<(limit / step) {
                    var grew = false
                    if mismatch(rows: (top - band)..<top, columns: left..<right) ?? false { top -= step; grew = true }
                    if mismatch(rows: bottom..<(bottom + band), columns: left..<right) ?? false { bottom += step; grew = true }
                    if mismatch(rows: top..<bottom, columns: (left - band)..<left) ?? false { left -= step; grew = true }
                    if mismatch(rows: top..<bottom, columns: right..<(right + band)) ?? false { right += step; grew = true }
                    if !grew { break }
                    guard top >= following.lowerBound, bottom <= following.upperBound, left >= 0, right <= width,
                          start.0 - top <= limit, bottom - start.1 <= limit,
                          start.2 - left <= limit, right - start.3 <= limit else { return nil }
                }
                // Still mismatched at the limit: not a self-contained region.
                if mismatch(rows: (top - band)..<top, columns: left..<right) ?? true { return nil }
                if mismatch(rows: bottom..<(bottom + band), columns: left..<right) ?? true { return nil }
                // Anchored to content: matching plain background above and below
                // proves nothing about where the region belongs.
                guard hasDetail(rows: (top - 2 * band)..<top, columns: left..<right)
                        || hasDetail(rows: bottom..<(bottom + 2 * band), columns: left..<right) else { return nil }
                return CGRect(x: left, y: top, width: right - left, height: bottom - top)
            }
            // Grown to the whole video, a region can reach the pointer; it is
            // pasted from a later frame instead, once the page has moved on.
            let grown = pastes.compactMap { consistentRegion($0, following: followingRows) }
            let accepted = grown.filter { rect in !(pointer.map { rect.intersects($0) } ?? false) }
            for rect in accepted {
                guard let piece = frame.cropping(to: rect) else { continue }
                _ = draw(piece, at: rect.offsetBy(dx: 0, dy: CGFloat(frameTop)))
            }
        }
        // Exact copies of content the pointer covered when it was appended.
        if frameTop >= 0 {
            for rect in patches {
                guard let piece = frame.cropping(to: rect) else { continue }
                _ = draw(piece, at: rect.offsetBy(dx: 0, dy: CGFloat(frameTop)))
            }
        }
        return true
    }

    /// Copies rows that were blank when they were appended from `frame`, whose
    /// top is at image row `top`, if it shows them drawn.
    private func drawLateRows(from frame: CGImage, top: Int, pointer: CGRect?) {
        guard !lateRows.isEmpty, let pixels = ScrollPixels(frame) else { return }
        let shown = Self.clampedRange(top + max(topBand, headerRows ?? 0), top + frameHeight - bottomRows)
        for rows in lateRows.drawn(in: pixels, top: top, visible: shown, columns: sampledContentColumns, canvas: canvas) {
            for span in ScrollLateRows.scrollingColumns(beside: rows, in: pixels, top: top, visible: shown, canvas: canvas,
                                                        before: ScrollPixels(reference)) {
                let rect = CGRect(x: span.lowerBound, y: rows.lowerBound - top, width: span.count, height: rows.count)
                guard !(pointer.map { rect.intersects($0) } ?? false), let piece = frame.cropping(to: rect) else { continue }
                _ = draw(piece, at: rect.offsetBy(dx: 0, dy: CGFloat(top)))
            }
        }
    }

    /// At most a few hundred of the columns that scroll, without a scroll bar
    /// at the right edge. A short heading may be all there is at the left.
    private var sampledContentColumns: [Int] {
        let columns = contentColumns.clamped(to: 0..<max(0, width - ScrollLateRows.scrollBarWidth(in: width)))
            .filter { sideScores.count != width || sideScores[$0] <= 0.2 }
        let step = max(1, columns.count / 400)
        return stride(from: 0, to: columns.count, by: step).map { columns[$0] }
    }

    // MARK: - Canvas writes

    private func draw(_ image: CGImage, at rect: CGRect) -> Bool {
        guard canvas.draw(image, at: rect) else { return false }
        markDirty(Int(rect.minY.rounded(.down))..<Int(rect.maxY.rounded(.up)))
        return true
    }

    private func fill(_ rect: CGRect, with color: CGColor) {
        canvas.fill(rect, with: color)
        markDirty(Int(rect.minY.rounded(.down))..<Int(rect.maxY.rounded(.up)))
    }

    private func truncate(to rows: Int) {
        canvas.truncate(to: rows)
        markDirty(canvas.rows..<canvas.rows)
    }

    private func markDirty(_ rows: Range<Int>) {
        guard preview != nil else { return }
        let low = max(0, rows.lowerBound)
        let range = low..<max(low, rows.upperBound)
        previewDirty = previewDirty.map { min($0.lowerBound, range.lowerBound)..<max($0.upperBound, range.upperBound) } ?? range
    }

    // MARK: - Output

    /// The held-back bottom banner, taken from the frame the image ends with.
    private var banner: CGImage? {
        guard geometryDecided, bottomRows > 0 else { return nil }
        return endFrame.cropping(to: CGRect(x: 0, y: frameHeight - bottomRows, width: width, height: bottomRows))
    }

    /// A reduced copy of the image as it would end now, for the live preview.
    func makePreviewImage() -> CGImage? {
        guard let preview else { return nil }
        if let dirty = previewDirty {
            preview.update(from: canvas, rows: dirty)
            previewDirty = nil
        }
        return preview.makeImage(contentRows: endRow, footer: banner)
    }

    /// The finished image. Hands the pixels over without copying them, so the
    /// stitcher can't be used afterwards.
    func makeImage() -> CGImage? {
        // A small final scroll never reached the append threshold.
        if !isComplete, let tail, previousOffset > rowsToRevisit {
            self.tail = nil
            _ = add(tail.frame, pointer: tail.pointer, force: true)
        }
        let banner = banner
        canvas.truncate(to: endRow)
        if let banner {
            guard canvas.draw(banner, at: CGRect(x: 0, y: canvas.rows, width: width, height: banner.height)) else { return nil }
        }
        isComplete = true
        return canvas.detachImage()
    }
}

// MARK: - Canvas

/// The stitched page: 32-bit rows in one growable block, drawn into in place.
/// Coordinates are image rows from the top.
nonisolated final class ScrollCanvas {
    let width: Int
    let colorSpace: CGColorSpace
    private let buffer: ScrollRowBuffer

    var rows: Int { buffer.rows }

    init(width: Int, colorSpace: CGColorSpace) {
        self.width = width
        self.colorSpace = colorSpace
        buffer = ScrollRowBuffer(bytesPerRow: width * 4)
    }

    /// Draws `image` into `rect`, growing the canvas when the rect reaches
    /// below it. False when the memory isn't available.
    func draw(_ image: CGImage, at rect: CGRect) -> Bool {
        let top = max(0, Int(rect.minY.rounded(.down))), bottom = Int(rect.maxY.rounded(.up))
        guard bottom > top else { return true }
        if bottom > buffer.rows, !buffer.resize(to: bottom) { return false }
        buffer.withContext(rows: top..<bottom, width: width, colorSpace: colorSpace) { context in
            context.setBlendMode(.copy)
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: rect.minX, y: CGFloat(bottom) - rect.maxY,
                                           width: rect.width, height: rect.height))
        }
        return true
    }

    func fill(_ rect: CGRect, with color: CGColor) {
        let top = max(0, Int(rect.minY.rounded(.down))), bottom = min(buffer.rows, Int(rect.maxY.rounded(.up)))
        guard bottom > top else { return }
        buffer.withContext(rows: top..<bottom, width: width, colorSpace: colorSpace) { context in
            context.setBlendMode(.copy)
            context.setFillColor(color)
            context.fill(CGRect(x: rect.minX, y: CGFloat(bottom) - rect.maxY, width: rect.width, height: rect.height))
        }
    }

    func truncate(to count: Int) {
        buffer.truncate(to: count)
    }

    /// Rec. 601 luma of one pixel, or nil outside the canvas.
    func luma(row: Int, x: Int) -> Int? {
        guard row >= 0, row < buffer.rows, x >= 0, x < width else { return nil }
        return buffer.withBytes { bytes in
            // BGRA in memory (32-bit little endian, alpha first).
            let o = row * buffer.bytesPerRow + x * 4
            return (Int(bytes[o + 2]) * 299 + Int(bytes[o + 1]) * 587 + Int(bytes[o]) * 114) / 1000
        }
    }

    /// Rec. 601 luma of `columns` in `range`, row by row.
    func lumas(columns: [Int], rows range: Range<Int>) -> [UInt8] {
        let columns = columns.filter { $0 >= 0 && $0 < width }, range = range.clamped(to: 0..<rows)
        guard !range.isEmpty, !columns.isEmpty else { return [] }
        return [UInt8](unsafeUninitializedCapacity: range.count * columns.count) { out, count in
            buffer.withBytes { bytes in
                for row in range {
                    let base = row * buffer.bytesPerRow
                    for x in columns {
                        let o = base + x * 4
                        out[count] = UInt8((Int(bytes[o + 2]) * 299 + Int(bytes[o + 1]) * 587 + Int(bytes[o]) * 114) / 1000)
                        count += 1
                    }
                }
            }
        }
    }

    /// `rows` as an image that borrows the canvas; only valid inside `body`.
    func withImage<R>(rows range: Range<Int>, _ body: (CGImage) -> R) -> R? {
        buffer.withImage(rows: range, width: width, colorSpace: colorSpace, body)
    }

    /// Moves the rows into a CGImage that frees them when it goes away.
    func detachImage() -> CGImage? {
        buffer.detachImage(width: width, colorSpace: colorSpace)
    }
}

// MARK: - Row storage

/// Rows of 32-bit pixels in one growable block, handed to the final CGImage
/// without a copy.
nonisolated final class ScrollRowBuffer {
    let bytesPerRow: Int
    private(set) var rows = 0
    private var capacity = 0
    private var storage: UnsafeMutableRawPointer?

    init(bytesPerRow: Int) {
        self.bytesPerRow = bytesPerRow
    }

    deinit { free(storage) }

    /// Makes room for `count` rows in total; false when the memory isn't available.
    private func reserve(rows needed: Int) -> Bool {
        guard needed > capacity else { return true }
        let grown = max(needed, capacity + capacity / 2, 256)
        let (bytes, overflow) = grown.multipliedReportingOverflow(by: bytesPerRow)
        guard !overflow, let block = realloc(storage, bytes) else { return false }
        storage = block
        capacity = grown
        return true
    }

    /// Grows (with transparent rows) or shrinks to `count` rows.
    func resize(to count: Int) -> Bool {
        let count = max(0, count)
        if count > rows {
            guard reserve(rows: count), let storage else { return false }
            memset(storage + rows * bytesPerRow, 0, (count - rows) * bytesPerRow)
        }
        rows = count
        return true
    }

    func truncate(to count: Int) {
        rows = max(0, min(rows, count))
    }

    func withBytes<R>(_ body: (UnsafePointer<UInt8>) -> R) -> R? {
        guard let storage else { return nil }
        return body(UnsafePointer(storage.assumingMemoryBound(to: UInt8.self)))
    }

    /// A bitmap context over `range`, drawing straight into the rows. CG's
    /// origin is the bottom-left of the band.
    func withContext(rows range: Range<Int>, width: Int, colorSpace: CGColorSpace, _ body: (CGContext) -> Void) {
        guard let storage, range.lowerBound >= 0, range.upperBound <= rows, !range.isEmpty,
              let context = CGContext(data: storage + range.lowerBound * bytesPerRow, width: width,
                                      height: range.count, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                      space: colorSpace, bitmapInfo: ScrollFrameAnalyzer.bitmapInfo.rawValue)
        else { return }
        body(context)
    }

    /// `range` as an image that borrows the buffer; only valid inside `body`.
    func withImage<R>(rows range: Range<Int>? = nil, width: Int, colorSpace: CGColorSpace, _ body: (CGImage) -> R) -> R? {
        let range = range ?? 0..<rows
        guard let storage, !range.isEmpty, range.lowerBound >= 0, range.upperBound <= rows,
              let data = CFDataCreateWithBytesNoCopy(
                nil, (storage + range.lowerBound * bytesPerRow).assumingMemoryBound(to: UInt8.self),
                range.count * bytesPerRow, kCFAllocatorNull),
              let provider = CGDataProvider(data: data),
              let image = CGImage(width: width, height: range.count, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: bytesPerRow, space: colorSpace,
                                  bitmapInfo: ScrollFrameAnalyzer.bitmapInfo, provider: provider,
                                  decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return body(image)
    }

    /// Moves the rows into a CGImage that frees them when it goes away.
    func detachImage(width: Int, colorSpace: CGColorSpace) -> CGImage? {
        guard rows > 0, let block = storage else { return nil }
        let byteCount = rows * bytesPerRow
        let owned = realloc(block, byteCount) ?? block
        storage = nil
        capacity = 0
        let height = rows
        rows = 0
        guard let provider = CGDataProvider(dataInfo: nil, data: owned, size: byteCount, releaseData: { _, data, _ in
            free(UnsafeMutableRawPointer(mutating: data))
        }) else {
            free(owned)
            return nil
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: bytesPerRow, space: colorSpace,
                       bitmapInfo: ScrollFrameAnalyzer.bitmapInfo, provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

// MARK: - Preview

/// A narrow copy of the stitched page, kept up to date band by band so the
/// live preview never has to rescale the full image.
nonisolated final class ScrollPreviewBuffer {
    private let sourceWidth: Int
    private let width: Int
    private let scale: Double
    private let colorSpace: CGColorSpace
    private let rows: ScrollRowBuffer

    init(sourceWidth: Int, width: Int, colorSpace: CGColorSpace) {
        self.sourceWidth = sourceWidth
        self.width = max(1, min(width, sourceWidth))
        scale = Double(self.width) / Double(max(1, sourceWidth))
        self.colorSpace = colorSpace
        rows = ScrollRowBuffer(bytesPerRow: self.width * 4)
    }

    private func previewRow(_ contentRow: Int) -> Int {
        Int((Double(contentRow) * scale).rounded())
    }

    /// Fits the preview to the canvas and redraws the preview rows covering
    /// canvas `dirty` rows.
    func update(from canvas: ScrollCanvas, rows dirty: Range<Int>) {
        let total = previewRow(canvas.rows)
        guard rows.resize(to: total) else { return }
        let start = max(0, min(previewRow(dirty.lowerBound) - 1, total))
        let end = min(total, previewRow(dirty.upperBound) + 1)
        guard end > start else { return }
        let sourceStart = max(0, Int((Double(start) / scale).rounded(.down)))
        let sourceEnd = min(canvas.rows, Int((Double(end) / scale).rounded(.up)))
        guard sourceEnd > sourceStart else { return }
        _ = canvas.withImage(rows: sourceStart..<sourceEnd) { image in
            rows.withContext(rows: start..<end, width: width, colorSpace: colorSpace) { context in
                context.setBlendMode(.copy)
                context.interpolationQuality = .medium
                // The source band starts at preview row sourceStart * scale,
                // which can sit slightly above `start`.
                let offset = Double(sourceStart) * scale - Double(start)
                let height = Double(sourceEnd - sourceStart) * scale
                context.draw(image, in: CGRect(x: 0, y: Double(end - start) + -offset - height,
                                               width: Double(width), height: height))
            }
        }
    }

    /// The preview of the first `contentRows` canvas rows, with `footer` (if
    /// any) scaled onto the bottom.
    func makeImage(contentRows: Int, footer: CGImage?) -> CGImage? {
        let footerHeight = footer.map { max(1, previewRow($0.height)) } ?? 0
        let shown = min(rows.rows, previewRow(contentRows))
        let height = shown + footerHeight
        guard height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: colorSpace,
                                      bitmapInfo: ScrollFrameAnalyzer.bitmapInfo.rawValue) else { return nil }
        context.interpolationQuality = .medium
        _ = rows.withImage(rows: 0..<shown, width: width, colorSpace: colorSpace) { image in
            context.draw(image, in: CGRect(x: 0, y: footerHeight, width: width, height: shown))
        }
        if let footer {
            context.draw(footer, in: CGRect(x: 0, y: 0, width: width, height: footerHeight))
        }
        return context.makeImage()
    }
}
