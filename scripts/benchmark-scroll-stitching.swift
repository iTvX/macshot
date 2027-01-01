// Scroll stitching on recorded frames, without a screen or permissions.
// Build: swiftc -O -swift-version 5 -default-isolation MainActor -parse-as-library macshot/Capture/{ScrollFrameAnalyzer,ScrollFrameMatcher,ScrollPageLocator,ScrollRowVote,ScrollLateRows,ScrollStitcher}.swift scripts/benchmark-scroll-stitching.swift -o /tmp/macshot-scroll-benchmark
// Run: /tmp/macshot-scroll-benchmark <frames-directory>... [--output <directory>]
//
// Each directory holds one capture: PNG grabs of the same region named so they
// sort in capture order (f000.png, f001.png, ...). Grab them from real pages
// (sticky headers, sidebars, cookie panels, videos); synthetic noise doesn't
// predict how the matcher behaves. An optional meta.json with the page's
// scroll position at each grab, {"offsets": [0, 140, ...], "dsf": 2} (CSS
// pixels and device scale), lets the run check the stitched height: the first
// frame plus the distance scrolled. Taller means duplicated rows, shorter lost
// ones. For a page scrolled back up, "ups" says for each grab whether the wheel
// last went up (1) or down (0), as the app tells the stitcher; without it, the
// direction comes from the offsets. Frames of third-party pages are not
// committed; keep them local.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
struct ScrollStitchingBenchmark {
    static func load(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    static func main() {
        var arguments = Array(CommandLine.arguments.dropFirst())
        var outputDirectory: URL?
        if let index = arguments.firstIndex(of: "--output"), index + 1 < arguments.count {
            outputDirectory = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
            arguments.removeSubrange(index...(index + 1))
        }
        guard !arguments.isEmpty else {
            print("usage: macshot-scroll-benchmark <frames-directory>... [--output <directory>]")
            exit(2)
        }
        var exact = 0, checked = 0
        for path in arguments {
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            let frames = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension.lowercased() == "png" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard let firstImage = frames.first.flatMap(load) else {
                print("\(directory.lastPathComponent): no frames")
                continue
            }
            let space = ScrollFrameAnalyzer.workingColorSpace(for: firstImage)
            func normalised(_ image: CGImage) -> CGImage? {
                ScrollFrameAnalyzer.frame(from: image, colorSpace: space)?.makeImage()
            }
            let started = Date()
            guard let first = normalised(firstImage),
                  let stitcher = ScrollStitcher(firstFrame: first, configuration: .init(
                    maximumHeight: ScrollCaptureLimits.rows, handlesPinnedContent: true, previewWidth: 400))
            else {
                print("\(directory.lastPathComponent): unsupported frames")
                continue
            }
            let meta = (try? Data(contentsOf: directory.appendingPathComponent("meta.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let offsets = meta?["offsets"] as? [Double] ?? [], ups = meta?["ups"] as? [Int]
            var lost = 0, scrollingBack = false
            for (index, url) in frames.enumerated().dropFirst() {
                guard let image = load(url).flatMap(normalised) else { continue }
                if let ups, ups.indices.contains(index) {
                    scrollingBack = ups[index] != 0
                } else if offsets.indices.contains(index), offsets[index] != offsets[index - 1] {
                    scrollingBack = offsets[index] < offsets[index - 1]
                }
                if stitcher.process(image, scrollingBack: scrollingBack) == .lost { lost += 1 }
                _ = stitcher.makePreviewImage()
            }
            guard let result = stitcher.makeImage() else {
                print("\(directory.lastPathComponent): no image")
                continue
            }
            let milliseconds = Int(Date().timeIntervalSince(started) * 1000)
            var line = "\(directory.lastPathComponent): \(frames.count) frames, \(result.width)x\(result.height), "
                + "\(stitcher.appendedStrips) strips, \(lost) lost, \(milliseconds) ms"
            if let firstOffset = offsets.first, let lastOffset = offsets.last {
                let scale = meta?["dsf"] as? Double ?? 1
                let expected = first.height + Int(((lastOffset - firstOffset) * scale).rounded())
                let error = result.height - expected
                checked += 1
                if abs(error) <= 20 { exact += 1 }
                line += ", expected \(expected) (\(error >= 0 ? "+" : "")\(error))"
            }
            print(line)
            if let outputDirectory,
               let destination = CGImageDestinationCreateWithURL(
                outputDirectory.appendingPathComponent(directory.lastPathComponent + ".png") as CFURL,
                UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(destination, result, nil)
                CGImageDestinationFinalize(destination)
            }
        }
        if checked > 0 { print("within 20 rows of the scrolled distance: \(exact) of \(checked)") }
    }
}

/// The engine's hard ceiling, without linking the engine.
enum ScrollCaptureLimits {
    static let rows = 100_000
}
