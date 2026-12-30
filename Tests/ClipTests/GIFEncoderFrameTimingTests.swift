import CoreVideo
import ImageIO
import XCTest
@testable import Clip

/// A GIF must last as long as the recording, whatever the source frame rate.
/// Recordings have a variable one: a still screen sends no frames.
final class GIFEncoderFrameTimingTests: XCTestCase {
    func testConstantFrameRatesKeepTheirLength() throws {
        for fps in [8, 15, 24, 30, 60] {
            let delays = try encode((0..<(fps * 3)).map { (Double($0) / Double(fps), 255) }, end: 3).map(\.delay)
            XCTAssertEqual(delays.reduce(0, +), 3, accuracy: 0.02, "\(fps) fps")
            XCTAssertLessThanOrEqual(delays.count, 45)
        }
    }

    /// 1 s of motion, 8 s still, 1 s of motion. Used to come out as 4.2 s.
    func testStillStretchesKeepTheirLength() throws {
        let times = (0..<30).map { Double($0) / 30 } + (0..<30).map { 9 + Double($0) / 30 }
        let frames = try encode(times.map { ($0, 255) }, end: 10)
        XCTAssertEqual(frames.map(\.delay).reduce(0, +), 10, accuracy: 0.02)
        XCTAssertEqual(try XCTUnwrap(frames.map(\.delay).max()), 8, accuracy: 0.15)
    }

    /// Two frames in one slot: the second is what stays on screen.
    func testThePictureBeforeAStillStretchIsKept() throws {
        let frames = try encode([(0, 0), (0.5, 0), (0.52, 255)], end: 4)
        XCTAssertEqual(frames.last?.gray, 255)
        XCTAssertEqual(frames.map(\.delay).reduce(0, +), 4, accuracy: 0.02)
    }

    func testASingleFrameLastsTheWholeRecording() throws {
        XCTAssertEqual(try encode([(0, 9)], end: 5).map(\.delay).reduce(0, +), 5, accuracy: 0.02)
    }

    /// A long take is encoded in pieces and joined; it must play the same.
    func testJoinedSegmentsMatchOneEncode() throws {
        let input = (0..<40).map { (Double($0) / 15, UInt8($0 * 6)) }
        let whole = try encode(input, end: 3), joined = try encode(input, end: 3, maxSegmentBytes: 7 * 64)
        XCTAssertEqual(joined.map(\.delay), whole.map(\.delay))
        // Colors are rounded to a palette either way.
        for (frame, source) in zip(joined, input) { XCTAssertEqual(Double(frame.gray), Double(source.1), accuracy: 6) }
    }

    private func encode(_ input: [(time: Double, gray: UInt8)], end: Double,
                        maxSegmentBytes: Int = .max) throws -> [(delay: Double, gray: Int)] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clip-gif-timing-\(UUID().uuidString).gif")
        defer { try? FileManager.default.removeItem(at: url) }
        let encoder = GIFEncoder(url: url, fps: 15, maxSegmentBytes: maxSegmentBytes)
        for frame in input { encoder.addFrame(try RecordingFixture.buffer(gray: frame.gray), at: frame.time) }
        XCTAssertTrue(encoder.finish(at: end))
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try (0..<CGImageSourceGetCount(source)).map { index in
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let gif = try XCTUnwrap(properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any])
            let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, index, nil)))
            let gray = Int(((rep.colorAt(x: 1, y: 1)?.redComponent ?? 0) * 255).rounded())
            return (try XCTUnwrap(gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double), gray)
        }
    }
}

enum RecordingFixture {
    static func buffer(gray: UInt8, width: Int = 4, height: Int = 4) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ] as CFDictionary, &buffer)
        let result = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(result, [])
        memset(CVPixelBufferGetBaseAddress(result), Int32(gray), CVPixelBufferGetDataSize(result))
        CVPixelBufferUnlockBaseAddress(result, [])
        return result
    }
}
