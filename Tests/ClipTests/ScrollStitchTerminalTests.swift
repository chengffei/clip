import AppKit
import XCTest
@testable import Clip

/// Terminal-like pages (dark background, monospaced lines, uneven scroll steps)
/// once stitched with seams several pixels off, cutting lines in half
/// (2026-10-28). The stitched result must match the page pixel for pixel.
final class ScrollStitchTerminalTests: XCTestCase {
    private let width = 760
    private let frameHeight = 908
    private let lineHeight = 34

    func testUnevenScrollStepsStitchExactly() throws {
        let shifts = [510, 442, 170, 680, 578, 238]
        let pageHeight = frameHeight + shifts.reduce(0, +)
        let page = makePage(height: pageHeight)

        var frames: [NSImage] = []
        var top = 0
        frames.append(slice(page, top: top))
        for shift in shifts {
            top += shift
            frames.append(slice(page, top: top))
        }

        let result = ScrollCapturer.stitchForTesting(frames)
        XCTAssertEqual(result.accepted, frames.count)
        let stitched = try XCTUnwrap(result.image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(stitched.height, pageHeight)
        XCTAssertEqual(rowMismatches(stitched, page), 0, "stitched rows differ from the page")
    }

    /// Scrolling faster than the polls leaves no overlap; that frame must be
    /// turned away instead of spliced in, and capture resumes once frames
    /// overlap again.
    func testFrameWithoutOverlapIsRejected() throws {
        let page = makePage(height: 2400)
        let frames = [slice(page, top: 0), slice(page, top: 1200), slice(page, top: 500)]
        let result = ScrollCapturer.stitchForTesting(frames)
        XCTAssertEqual(result.accepted, 2)
        let stitched = try XCTUnwrap(result.image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let expected = try XCTUnwrap(page.cropping(to: CGRect(x: 0, y: 0, width: width, height: frameHeight + 500)))
        XCTAssertEqual(rowMismatches(stitched, expected), 0)
    }

    /// Terminals keep the newest output at the bottom, so people scroll up.
    /// Those frames once all got turned away (2026-10-28).
    func testScrollingUpStitchesTopToBottom() throws {
        let page = makePage(height: 2600)
        let tops = [1600, 1100, 700, 120]
        let result = ScrollCapturer.stitchForTesting(tops.map { slice(page, top: $0) })
        XCTAssertEqual(result.accepted, tops.count)
        let stitched = try XCTUnwrap(result.image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let expected = try XCTUnwrap(page.cropping(to: CGRect(x: 0, y: 120, width: width, height: 1600 + frameHeight - 120)))
        XCTAssertEqual(rowMismatches(stitched, expected), 0)
    }

    /// A modal's fixed Cancel / Save row was stitched into every band when
    /// frames came through the motion tracker (2026-11-04). The footer must
    /// appear once, at the end.
    func testTrackedFramesKeepStickyFooterOnce() throws {
        let footerHeight = 160
        let shifts = [180, 182, 178, 180, 184, 180]
        let pageHeight = frameHeight + shifts.reduce(0, +)
        let page = makePage(height: pageHeight)
        var tops = [0]
        for shift in shifts { tops.append(tops.last! + shift) }
        let frames = tops.map { slice(page, top: $0, footerHeight: footerHeight) }

        let result = ScrollCapturer.stitchForTesting(frames, tracking: true)
        XCTAssertEqual(result.accepted, frames.count)
        let stitched = try XCTUnwrap(result.image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let contentHeight = pageHeight - footerHeight
        XCTAssertEqual(stitched.height, pageHeight)
        let content = try XCTUnwrap(stitched.cropping(to: CGRect(x: 0, y: 0, width: width, height: contentHeight)))
        let expected = try XCTUnwrap(page.cropping(to: CGRect(x: 0, y: 0, width: width, height: contentHeight)))
        XCTAssertEqual(rowMismatches(content, expected), 0, "footer leaked into the stitched content")
    }

    /// A clicked window is captured to its edges, so every frame shows desktop
    /// outside its rounded bottom corners. Only the last frame's may stay
    /// (WeChat mini program, 2026-12-26).
    func testWindowCornersDoNotRepeatAtSeams() throws {
        let radius = 52
        for tops in [[0, 240, 480, 730, 960], [960, 730, 480, 240, 0]] {
            let page = makePage(height: frameHeight + 960)
            let frames = tops.map { slice(page, top: $0, cornerRadius: radius) }
            let result = ScrollCapturer.stitchForTesting(frames, tracking: true, windowCornerRows: 64)
            XCTAssertEqual(result.accepted, frames.count)
            let stitched = try XCTUnwrap(result.image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            XCTAssertEqual(stitched.height, page.height)
            // Skip the page's own top and bottom, where the corners belong.
            let middle = CGRect(x: 0, y: radius, width: width, height: page.height - 64 - radius)
            let content = try XCTUnwrap(stitched.cropping(to: middle))
            let expected = try XCTUnwrap(page.cropping(to: middle))
            XCTAssertEqual(strictRowMismatches(content, expected), 0, "corner pixels leaked into the seams")
        }
    }

    /// The preview once stopped at the last kept frame and dropped the footer,
    /// so it looked cut off until the capture was finished (2026-12-26).
    func testPreviewShowsThePageUpToTheCurrentScrollPosition() throws {
        let footer = 160, page = makePage(height: frameHeight + 700)
        // The last step is under a quarter frame: tracked, but not kept.
        for tops in [[0, 100, 260, 400, 560, 700], [700, 600, 440, 300, 140, 0], [300, 200, 300, 460, 600, 700]] {
            var previews: [NSImage] = []
            let result = ScrollCapturer.stitchForTesting(
                tops.map { slice(page, top: $0, footerHeight: footer) }, tracking: true, windowCornerRows: 64,
                minimumNewRows: frameHeight / 4, previewSink: { image, _ in previews.append(image) })
            XCTAssertLessThan(result.accepted, tops.count)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let preview = try XCTUnwrap(previews.last)
            let first = tops.last! == 0 ? 0 : tops[0]
            let covered = frameHeight + 700 - first
            XCTAssertEqual(preview.size.height, CGFloat(covered) / 2, accuracy: 0.5)

            // Same picture as the page, with the footer once at the bottom.
            let cg = try XCTUnwrap(preview.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let whole = try XCTUnwrap(page.cropping(to: CGRect(x: 0, y: first, width: width, height: covered)))
            let mismatched = thumbnailMismatches(cg, whole, ignoringBottom: footer)
            // Lone rows differ by resampling; a misplaced band is a run of them
            // (a text line is about 8 thumbnail rows).
            let runs = mismatched.filter { mismatched.contains($0 + 1) && mismatched.contains($0 + 2) }
            XCTAssertEqual(runs, [], "tops \(tops)")
            let last = rgba(cg).suffix(cg.width * 4 * 3).prefix(cg.width * 2)
            XCTAssertGreaterThan(last.reduce(0) { $0 + Int($1) } / last.count, 240, "footer missing for tops \(tops)")
        }
    }

    func testPreviewWindowFitsTheWholePage() {
        // The mini program capture that looked cut: 414 x 2140 pt.
        let fits = ScrollPreviewWindow.layout(imageSize: NSSize(width: 414, height: 2140), selectionHeight: 780)
        XCTAssertEqual(fits.shownFraction, 1)
        XCTAssertEqual(fits.size.width, 96)
        let long = ScrollPreviewWindow.layout(imageSize: NSSize(width: 414, height: 6000), selectionHeight: 780)
        XCTAssertEqual(long.shownFraction, 1, accuracy: 0.02)
        XCTAssertLessThan(long.size.width, 96)
        XCTAssertLessThan(ScrollPreviewWindow.layout(imageSize: NSSize(width: 414, height: 20000), selectionHeight: 780).shownFraction, 1)
    }

    /// Thumbnail rows that differ from the page scaled down the same way. A
    /// band may land one thumbnail row off, since bands start on whole rows.
    private func thumbnailMismatches(_ thumbnail: CGImage, _ page: CGImage, ignoringBottom: Int) -> [Int] {
        let context = CGContext(
            data: nil, width: thumbnail.width, height: thumbnail.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .medium
        context.draw(page, in: CGRect(x: 0, y: 0, width: thumbnail.width, height: thumbnail.height))
        let a = rgba(thumbnail), b = rgba(context.makeImage()!), stride = thumbnail.width * 4
        let end = thumbnail.height - ignoringBottom * thumbnail.height / page.height - 2
        return (1..<end).filter { row in
            (-1...1).map { shift in
                (0..<stride).reduce(0) { $0 + abs(Int(a[row * stride + $1]) - Int(b[(row + shift) * stride + $1])) }
            }.min()! > stride * 10
        }
    }

    // MARK: - Fixtures

    private func makePage(height: Int) -> CGImage {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(srgbRed: 0.16, green: 0.17, blue: 0.2, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        let words = ["release", "dist/Clip-0.3.0.dmg", "scroll capture", "overlap", "gh auth switch",
                     "shasum -a 256", "README.zh-CN.md", "Finder", "background.tiff", "commit", "push"]
        var seed: UInt64 = 7
        func next() -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(seed >> 33)
        }
        var y = height - lineHeight
        var line = 0
        while y > 0 {
            line += 1
            if next() % 5 != 0 {
                let text = (0..<(1 + next() % 5)).map { _ in words[next() % words.count] }.joined(separator: " ")
                NSString(string: "\(line) \(text)").draw(at: NSPoint(x: 12 + next() % 40, y: y + 6), withAttributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 22, weight: .regular),
                    .foregroundColor: NSColor(white: 0.85, alpha: 1),
                ])
            }
            y -= lineHeight
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage!
    }

    private func slice(_ page: CGImage, top: Int, footerHeight: Int = 0) -> NSImage {
        let cg = page.cropping(to: CGRect(x: 0, y: top, width: width, height: frameHeight))!
        let size = NSSize(width: width / 2, height: frameHeight / 2)
        guard footerHeight > 0 else { return NSImage(cgImage: cg, size: size) }
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: frameHeight,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current!.cgContext.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: frameHeight))
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: footerHeight).fill()
        NSColor(srgbRed: 0.4, green: 0.4, blue: 0.85, alpha: 1).setFill()
        NSRect(x: width - 220, y: 40, width: 180, height: 80).fill()
        NSGraphicsContext.restoreGraphicsState()
        return NSImage(cgImage: rep.cgImage!, size: size)
    }

    /// The frame as seen through a window with rounded bottom corners over a
    /// bright desktop.
    private func slice(_ page: CGImage, top: Int, cornerRadius: Int) -> NSImage {
        let cg = page.cropping(to: CGRect(x: 0, y: top, width: width, height: frameHeight))!
        let context = CGContext(
            data: nil, width: width, height: frameHeight, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: page.colorSpace!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let bounds = CGRect(x: 0, y: 0, width: width, height: frameHeight)
        context.setFillColor(CGColor(srgbRed: 1, green: 0.5, blue: 0.1, alpha: 1))
        context.fill(bounds)
        // Taller than the frame, so only the bottom corners are cut.
        context.addPath(CGPath(
            roundedRect: CGRect(x: 0, y: 0, width: width, height: frameHeight + cornerRadius * 2),
            cornerWidth: CGFloat(cornerRadius), cornerHeight: CGFloat(cornerRadius), transform: nil))
        context.clip()
        context.draw(cg, in: bounds)
        return NSImage(cgImage: context.makeImage()!, size: NSSize(width: width / 2, height: frameHeight / 2))
    }

    /// Rows with any clearly different pixel; `rowMismatches` averages over
    /// the row and would miss a small corner.
    private func strictRowMismatches(_ lhs: CGImage, _ rhs: CGImage) -> Int {
        guard lhs.width == rhs.width, lhs.height == rhs.height else { return Int.max }
        let a = rgba(lhs), b = rgba(rhs), stride = lhs.width * 4
        return (0..<lhs.height).filter { row in
            (row * stride..<(row + 1) * stride).contains { abs(Int(a[$0]) - Int(b[$0])) > 40 }
        }.count
    }

    private func rgba(_ image: CGImage) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(
            data: &data, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return data
    }

    private func rowMismatches(_ lhs: CGImage, _ rhs: CGImage) -> Int {
        guard lhs.width == rhs.width, lhs.height == rhs.height else { return Int.max }
        let a = rgba(lhs), b = rgba(rhs)
        let stride = lhs.width * 4
        var mismatches = 0
        for row in 0..<lhs.height {
            var diff = 0
            for i in (row * stride)..<((row + 1) * stride) { diff += abs(Int(a[i]) - Int(b[i])) }
            if diff > lhs.width * 2 { mismatches += 1 }
        }
        return mismatches
    }
}
