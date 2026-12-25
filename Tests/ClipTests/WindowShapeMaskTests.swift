import AppKit
import AVFoundation
import CoreVideo
import ImageIO
import XCTest

@testable import Clip

final class WindowShapeMaskTests: XCTestCase {
    private let width = 120, height = 200

    func testOpaqueImageHasNoShape() {
        XCTAssertNil(WindowShapeMask(windowImage: windowImage { $0.fill(CGRect(x: 0, y: 0, width: 120, height: 200)) }))
    }

    func testTranslucentInteriorStaysVisible() throws {
        let image = windowImage { context in
            self.addPhone(to: context)
            context.fillPath()
            context.clear(CGRect(x: 40, y: 80, width: 40, height: 40))
        }
        let coverage = try XCTUnwrap(WindowShapeMask(windowImage: image)?.coverage(width: width, height: height))
        XCTAssertEqual(coverage[0], 0)
        XCTAssertEqual(coverage[100 * width + 60], 255)
        XCTAssertEqual(coverage[100 * width], 255)
    }

    /// Only the top-left corner is cut, so a flipped mask would show.
    func testFrameRendererPaintsOnlyTheOutsideWhite() throws {
        let shape = try XCTUnwrap(WindowShapeMask(windowImage: topLeftCutImage()))
        let renderer = WindowShapeFrameRenderer(shape: shape, width: width, height: height)
        let pool = try makePool()
        let source = try makeBuffer(pool)
        // Tagged like ScreenCaptureKit's frames: colors must pass through unconverted.
        CVBufferSetAttachment(source, kCVImageBufferCGColorSpaceKey, CGColorSpace(name: CGColorSpace.sRGB)!, .shouldPropagate)
        CVBufferSetAttachment(source, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(source, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        let output = try XCTUnwrap(renderer.render(source, pool: pool))
        XCTAssertEqual(pixel(output, 2, 2), [255, 255, 255])
        XCTAssertEqual(pixel(output, 117, 2), [30, 90, 200])
        XCTAssertEqual(pixel(output, 2, 197), [30, 90, 200])
        XCTAssertEqual(pixel(output, 60, 100), [30, 90, 200])
        XCTAssertEqual(pixel(source, 2, 2), [30, 90, 200], "the stream's buffer must stay untouched")
    }

    func testGIFKeepsTransparentCornersOnEveryFrame() throws {
        let shape = try XCTUnwrap(WindowShapeMask(windowImage: topLeftCutImage()))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).gif")
        defer { try? FileManager.default.removeItem(at: url) }
        let encoder = GIFEncoder(url: url, fps: 15, shape: shape)
        let pool = try makePool()
        for index in 0..<3 { encoder.addFrame(try makeBuffer(pool, red: UInt8(200 - index * 60)), at: Double(index) / 15) }
        XCTAssertTrue(encoder.finish(at: 0.2))
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 3)
        for index in 0..<3 {
            let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, index, nil)))
            XCTAssertEqual(rep.colorAt(x: 2, y: 2)?.alphaComponent, 0)
            XCTAssertEqual(rep.colorAt(x: 117, y: 2)?.alphaComponent, 1)
            XCTAssertEqual(rep.colorAt(x: 60, y: 100)?.alphaComponent, 1)
        }
    }

    /// The engine's path: shaped frames from the writer's own pool, encoded to
    /// MP4 and read back, must match an unshaped take away from the corner.
    func testShapedFramesSurviveMP4Encoding() async throws {
        let shape = try XCTUnwrap(WindowShapeMask(windowImage: topLeftCutImage()))
        let renderer = WindowShapeFrameRenderer(shape: shape, width: width, height: height)
        let plain = try await encodeAndDecode(renderer: nil)
        let shaped = try await encodeAndDecode(renderer: renderer)
        for value in pixel(shaped, 4, 4) { XCTAssertGreaterThan(value, 245) }
        for (x, y) in [(110, 10), (10, 190), (60, 100)] {
            for (a, b) in zip(pixel(plain, x, y), pixel(shaped, x, y)) {
                XCTAssertLessThanOrEqual(abs(Int(a) - Int(b)), 4)
            }
        }
    }

    private func encodeAndDecode(renderer: WindowShapeFrameRenderer?) async throws -> CVPixelBuffer {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: VideoEncodingSettings.outputSettings(
            width: width, height: height, fps: 30))
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let source = try makeBuffer(try makePool())
        CVBufferSetAttachment(source, kCVImageBufferCGColorSpaceKey, CGColorSpace(name: CGColorSpace.sRGB)!, .shouldPropagate)
        let writerPool = try XCTUnwrap(adaptor.pixelBufferPool)
        let frame = try renderer.map { try XCTUnwrap($0.render(source, pool: writerPool)) } ?? source
        XCTAssertTrue(adaptor.append(frame, withPresentationTime: .zero))
        input.markAsFinished()
        await writer.finishWriting()
        let asset = AVURLAsset(url: url)
        let loaded = try await VideoAssetMetadata.loadFirstVideoTrack(in: asset)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(loaded), outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        reader.add(output)
        reader.startReading()
        return try XCTUnwrap(output.copyNextSampleBuffer().flatMap(CMSampleBufferGetImageBuffer))
    }

    /// CLIP_WINDOW_PNG=window.png CLIP_FRAME_PNG=frame.png CLIP_SHAPE_OUT=dir
    func testRealFrame() throws {
        let env = ProcessInfo.processInfo.environment
        guard let windowPath = env["CLIP_WINDOW_PNG"], let framePath = env["CLIP_FRAME_PNG"],
              let out = env["CLIP_SHAPE_OUT"] else { throw XCTSkip("real captures not set") }
        func load(_ path: String) throws -> CGImage {
            try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: URL(fileURLWithPath: path)))?.cgImage)
        }
        let window = ScreenCapturer.windowImage(from: try load(windowPath), scale: 2)
        let rect = try XCTUnwrap(WindowEffects.contentRectInsideTransparentMargin(of: window))
        let shape = try XCTUnwrap(WindowShapeMask(windowImage: try XCTUnwrap(WindowEffects.cropped(window, to: rect))))
        let frame = try load(framePath)
        let pool = try makePool(frame.width, frame.height)
        let buffer = try makeBuffer(pool, image: frame)
        let renderer = WindowShapeFrameRenderer(shape: shape, width: frame.width, height: frame.height)
        let start = Date()
        var shaped: CVPixelBuffer?
        for _ in 0..<60 { shaped = renderer.render(buffer, pool: pool) }
        print("SHAPE ms per frame", Date().timeIntervalSince(start) * 1000 / 60)
        let result = CIImage(cvPixelBuffer: try XCTUnwrap(shaped))
        let cg = try XCTUnwrap(CIContext().createCGImage(result, from: result.extent))
        try NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: out + "/frame-mp4.png"))
        let encoder = GIFEncoder(url: URL(fileURLWithPath: out + "/frame.gif"), fps: 15, shape: shape)
        encoder.addFrame(try XCTUnwrap(shaped), at: 0)
        encoder.addFrame(try XCTUnwrap(shaped), at: 0.1)
        XCTAssertTrue(encoder.finish(at: 0.2))
    }

    private func addPhone(to context: CGContext) {
        context.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: width, height: height),
                               cornerWidth: 24, cornerHeight: 24, transform: nil))
    }

    private func topLeftCutImage() -> NSImage {
        windowImage { context in
            context.fill(CGRect(x: 0, y: 0, width: self.width, height: self.height))
            context.clear(CGRect(x: 0, y: self.height - 20, width: 20, height: 20))
        }
    }

    private func windowImage(_ draw: (CGContext) -> Void) -> NSImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(NSColor.white.cgColor)
        draw(context)
        return NSImage(cgImage: context.makeImage()!, size: NSSize(width: width, height: height))
    }

    private func makePool(_ width: Int? = nil, _ height: Int? = nil) throws -> CVPixelBufferPool {
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width ?? self.width,
            kCVPixelBufferHeightKey: height ?? self.height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]
        ] as CFDictionary, &pool)
        return try XCTUnwrap(pool)
    }

    private func makeBuffer(_ pool: CVPixelBufferPool, red: UInt8 = 30, image: CGImage? = nil) throws -> CVPixelBuffer {
        var created: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &created)
        let buffer = try XCTUnwrap(created)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let row = CVPixelBufferGetBytesPerRow(buffer)
        let base = CVPixelBufferGetBaseAddress(buffer)!
        if let image {
            let context = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: row,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return buffer
        }
        for y in 0..<h {
            for x in 0..<w {
                let p = base.advanced(by: y * row + x * 4).assumingMemoryBound(to: UInt8.self)
                p[0] = 200; p[1] = 90; p[2] = red; p[3] = 255
            }
        }
        return buffer
    }

    /// RGB
    private func pixel(_ buffer: CVPixelBuffer, _ x: Int, _ y: Int) -> [UInt8] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let p = CVPixelBufferGetBaseAddress(buffer)!
            .advanced(by: y * CVPixelBufferGetBytesPerRow(buffer) + x * 4).assumingMemoryBound(to: UInt8.self)
        return [p[2], p[1], p[0]]
    }
}
