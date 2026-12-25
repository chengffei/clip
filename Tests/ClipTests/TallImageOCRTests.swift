import AppKit
import XCTest
@testable import Clip

/// Long screenshots used to lose most of their text: the built-in model saw
/// them shrunk to nothing, and Vision returned nothing at all.
final class TallImageOCRTests: XCTestCase {
    func testOrdinaryImagesAreReadWhole() {
        for (width, height) in [(3024, 1964), (1964, 3024), (400, 4000), (56, 38), (1600, 4000)] {
            XCTAssertEqual(TallImagePieces.ranges(width: width, height: height), [0..<height])
        }
    }

    func testPiecesCoverTheImageAndOverlap() {
        for (width, height) in [(1600, 4001), (1600, 13480), (900, 40000), (6000, 30000), (60, 9000)] {
            let ranges = TallImagePieces.ranges(width: width, height: height)
            let scale = min(1, 2000 / Double(width))
            XCTAssertGreaterThan(ranges.count, 1)
            XCTAssertEqual(ranges.first?.lowerBound, 0)
            XCTAssertEqual(ranges.last?.upperBound, height)
            for (one, next) in zip(ranges, ranges.dropFirst()) {
                XCTAssertGreaterThanOrEqual(Double(one.upperBound - next.lowerBound) * scale, 235)
            }
            for range in ranges { XCTAssertLessThanOrEqual(Double(range.count) * scale, 2001) }
        }
    }

    func testTheSeamRunsBetweenLines() throws {
        let image = try XCTUnwrap(Self.page(lines: 100, width: 800, step: 44, font: 22))
        for top in stride(from: 1000, to: 1300, by: 17) {
            let seam = TallImagePieces.seam(in: image, between: top, and: top + 240)
            XCTAssertTrue((top + 60...top + 180).contains(seam))
            let row = try XCTUnwrap(image.cropping(to: CGRect(x: 0, y: seam, width: 800, height: 1)))
            let pixels = try XCTUnwrap(RGBImage(row)).pixels
            XCTAssertTrue(pixels.allSatisfy { $0 > 240 }, "seam \(seam) cuts through text")
        }
    }

    func testBuiltInModelReadsEveryLineOnce() throws {
        let image = try XCTUnwrap(Self.page(lines: 110, width: 700, step: 48, font: 24))
        let lines = try PPOCREngine.shared.recognize(image)
        XCTAssertEqual(lines.map { $0.text.filter { !$0.isWhitespace } }, Self.expected(110))
        try checkPositions(lines, image: image, step: 48)
    }

    func testVisionReadsEveryLineOnce() async throws {
        let image = try XCTUnwrap(Self.page(lines: 260, width: 700, step: 48, font: 24))
        let lines = await OCRService.recognizeLines(image: NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)))
        XCTAssertEqual(lines.map { $0.text.filter { !$0.isWhitespace } }, Self.expected(260))
        try checkPositions(lines, image: image, step: 48)
    }

    private func checkPositions(_ lines: [RecognizedTextLine], image: CGImage, step: Int) throws {
        for (index, line) in lines.enumerated() {
            let middle = (1 - line.boundingBox.midY) * CGFloat(image.height)
            XCTAssertEqual(middle, CGFloat(20 + index * step + step / 2), accuracy: CGFloat(step) / 2)
        }
    }

    private static func expected(_ count: Int) -> [String] { (0..<count).map { "第\(1000 + $0)行长截图测试" } }

    private static func page(lines: Int, width: Int, step: Int, font: CGFloat) -> CGImage? {
        let height = lines * step + 40
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for index in 0..<lines {
            ("第 \(1000 + index) 行长截图测试" as NSString).draw(
                at: NSPoint(x: 40, y: height - 20 - (index + 1) * step + 10),
                withAttributes: [.font: NSFont.systemFont(ofSize: font), .foregroundColor: NSColor.black]
            )
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }
}
