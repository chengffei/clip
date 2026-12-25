import AppKit
import XCTest

@testable import Clip

final class WindowEffectsTests: XCTestCase {
    /// Regression for #153. Full-screen Chromium can return a direct-window
    /// alpha plane with a transparent vertical band even though the composed
    /// display pixels are visibly opaque. That alpha is not a valid silhouette
    /// for the frozen display crop and must not punch a hole into it.
    func testDisplayFillingWindowIgnoresTransparentBandInDirectWindowAlpha() throws {
        let snapshot = makeImage(width: 100, height: 100) { context in
            context.setFillColor(NSColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        }
        let directWindow = makeImage(width: 100, height: 100) { context in
            context.setFillColor(NSColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 80, height: 100))
            context.fill(CGRect(x: 95, y: 0, width: 5, height: 100))
        }

        let result = WindowEffects.compositedWindowImage(
            snapshotImage: snapshot,
            directWindowImage: directWindow,
            captureRect: CGRect(x: 0, y: 0, width: 100, height: 100),
            displayBounds: CGRect(x: 0, y: 0, width: 100, height: 100)
        )

        XCTAssertEqual(try alpha(at: CGPoint(x: 90, y: 50), in: result), 255)
    }

    func testShadowKeepsWideGamutColors() throws {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        func context(_ width: Int, _ height: Int) throws -> CGContext {
            try XCTUnwrap(CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
        }
        let source = try context(40, 40)
        source.setFillColor(try XCTUnwrap(CGColor(colorSpace: p3, components: [1, 0, 0, 1])))
        source.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        let image = NSImage(cgImage: try XCTUnwrap(source.makeImage()), size: NSSize(width: 40, height: 40))

        let shadowed = WindowEffects.withShadow(image, size: 12)
        let output = try XCTUnwrap(shadowed.cgImagePreservingBacking())
        XCTAssertGreaterThan(output.width, 40)
        XCTAssertEqual(output.colorSpace?.name, CGColorSpace.displayP3)
        // Sample the middle of the window: sRGB would read about 234, 51, 35.
        let padding = WindowEffects.shadowPadding(forSize: 12)
        let sample = try context(1, 1)
        sample.draw(output, in: CGRect(
            x: -padding.left - 20, y: -padding.bottom - 20,
            width: CGFloat(output.width), height: CGFloat(output.height)
        ))
        let pixel = try XCTUnwrap(sample.data).bindMemory(to: UInt8.self, capacity: 4)
        XCTAssertGreaterThanOrEqual(pixel[0], 253)
        XCTAssertLessThanOrEqual(pixel[1], 3)
        XCTAssertLessThanOrEqual(pixel[2], 3)
    }

    func testNearlyDisplayFillingWindowUsesSnapshotSilhouette() throws {
        let snapshot = makeOpaqueImage(width: 100, height: 100)
        let directWindow = makeImage(width: 100, height: 100) { context in
            context.setFillColor(NSColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 80, height: 100))
        }

        let result = WindowEffects.compositedWindowImage(
            snapshotImage: snapshot,
            directWindowImage: directWindow,
            captureRect: CGRect(x: 0.5, y: 5, width: 99, height: 90),
            displayBounds: CGRect(x: 0, y: 0, width: 100, height: 100)
        )

        XCTAssertEqual(try alpha(at: CGPoint(x: 90, y: 50), in: result), 255)
    }

    func testOrdinaryWindowRejectsSubstantialTransparentEdgeBand() throws {
        let snapshot = makeOpaqueImage(width: 100, height: 100)
        let directWindow = makeImage(width: 100, height: 100) { context in
            context.setFillColor(NSColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 80, height: 100))
        }

        let result = WindowEffects.compositedWindowImage(
            snapshotImage: snapshot,
            directWindowImage: directWindow,
            captureRect: CGRect(x: 10, y: 10, width: 80, height: 80),
            displayBounds: CGRect(x: 0, y: 0, width: 100, height: 100)
        )

        XCTAssertEqual(try alpha(at: CGPoint(x: 90, y: 50), in: result), 255)
    }

    func testOrdinaryWindowStillBorrowsReliableDirectWindowAlpha() throws {
        let snapshot = makeOpaqueImage(width: 100, height: 100)
        let directWindow = makeImage(width: 100, height: 100) { context in
            context.setFillColor(NSColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
            context.clear(CGRect(x: 40, y: 40, width: 20, height: 20))
        }

        let result = WindowEffects.compositedWindowImage(
            snapshotImage: snapshot,
            directWindowImage: directWindow,
            captureRect: CGRect(x: 10, y: 10, width: 80, height: 80),
            displayBounds: CGRect(x: 0, y: 0, width: 100, height: 100)
        )

        XCTAssertEqual(try alpha(at: CGPoint(x: 50, y: 50), in: result), 0)
        XCTAssertEqual(try alpha(at: CGPoint(x: 90, y: 50), in: result), 255)
    }

    /// iPhone Mirroring: a rounded phone inside a larger transparent window.
    func testDeviceShapedWindowKeepsItsOwnRoundedShape() throws {
        let direct = makeDeviceImage()
        let result = WindowEffects.compositedWindowImage(
            snapshotImage: makeOpaqueImage(width: 200, height: 300),
            directWindowImage: direct,
            captureRect: CGRect(x: 10, y: 10, width: 200, height: 300),
            displayBounds: CGRect(x: 0, y: 0, width: 1000, height: 1000)
        )
        XCTAssertEqual(try alpha(at: CGPoint(x: 100, y: 10), in: result), 0)
        XCTAssertEqual(try alpha(at: CGPoint(x: 9, y: 39), in: result), 0)
        XCTAssertEqual(try alpha(at: CGPoint(x: 100, y: 150), in: result), 255)
    }

    func testDeviceShapedWindowTrimsToVisibleShape() throws {
        let direct = makeDeviceImage()
        let rect = try XCTUnwrap(WindowEffects.contentRectInsideTransparentMargin(of: direct))
        XCTAssertEqual(rect, CGRect(x: 8, y: 38, width: 184, height: 254))
        let cropped = try XCTUnwrap(WindowEffects.cropped(direct, to: rect))
        XCTAssertEqual(cropped.size, rect.size)
        XCTAssertEqual(try alpha(at: CGPoint(x: 0, y: 0), in: cropped), 0)
        XCTAssertEqual(try alpha(at: CGPoint(x: 92, y: 0), in: cropped), 255)
        XCTAssertEqual(try alpha(at: CGPoint(x: 0, y: 127), in: cropped), 255)
    }

    func testTruncatedAndMarginlessWindowsAreNotTrimmed() {
        let truncated = makeImage(width: 100, height: 100) { context in
            context.setFillColor(NSColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 80, height: 100))
        }
        XCTAssertNil(WindowEffects.contentRectInsideTransparentMargin(of: truncated))
        let ordinary = makeImage(width: 100, height: 100) { context in
            context.setFillColor(NSColor.white.cgColor)
            context.addPath(CGPath(
                roundedRect: CGRect(x: 0, y: 0, width: 100, height: 100),
                cornerWidth: 16, cornerHeight: 16, transform: nil
            ))
            context.fillPath()
        }
        XCTAssertNil(WindowEffects.contentRectInsideTransparentMargin(of: ordinary))
    }

    /// Checks real window captures: CLIP_WINDOW_PNG=a.png[:b.png] swift test --filter WindowEffectsTests
    func testRealWindowCaptures() throws {
        guard let paths = ProcessInfo.processInfo.environment["CLIP_WINDOW_PNG"] else {
            throw XCTSkip("CLIP_WINDOW_PNG not set")
        }
        for path in paths.split(separator: ":").map(String.init) {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let cg = try XCTUnwrap(NSBitmapImageRep(data: data)?.cgImage)
            let image = ScreenCapturer.windowImage(from: cg, scale: 2)
            let rect = WindowEffects.contentRectInsideTransparentMargin(of: image)
            print("WINDOW", path, image.size, rect.map { "\($0)" } ?? "no trim")
            guard let rect, let direct = WindowEffects.cropped(image, to: rect) else { continue }
            let backdrop = makeImage(width: Int(rect.width * 2), height: Int(rect.height * 2)) { context in
                context.setFillColor(NSColor.systemPink.cgColor)
                context.fill(CGRect(x: 0, y: 0, width: rect.width * 2, height: rect.height * 2))
                context.draw(direct.cgImagePreservingBacking()!, in: CGRect(x: 0, y: 0, width: rect.width * 2, height: rect.height * 2))
            }
            let snapshot = NSImage(cgImage: backdrop.cgImagePreservingBacking()!, size: rect.size)
            let shaped = WindowEffects.compositedWindowImage(
                snapshotImage: snapshot, directWindowImage: direct,
                captureRect: rect.offsetBy(dx: 100, dy: 50),
                displayBounds: CGRect(x: 0, y: 0, width: 1512, height: 982)
            )
            let output = WindowEffects.withShadow(shaped, size: 20)
            let png = NSBitmapImageRep(cgImage: output.cgImagePreservingBacking()!)
                .representation(using: .png, properties: [:])
            try png?.write(to: URL(fileURLWithPath: path + ".shaped.png"))
        }
    }

    private func makeDeviceImage() -> NSImage {
        makeImage(width: 200, height: 300) { context in
            context.setFillColor(NSColor.white.cgColor)
            // Bottom-left origin: 38 above, 8 on the other sides.
            context.addPath(CGPath(
                roundedRect: CGRect(x: 8, y: 8, width: 184, height: 254),
                cornerWidth: 40, cornerHeight: 40, transform: nil
            ))
            context.fillPath()
        }
    }

    private func makeOpaqueImage(width: Int, height: Int) -> NSImage {
        makeImage(width: width, height: height) { context in
            context.setFillColor(NSColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    private func makeImage(
        width: Int,
        height: Int,
        draw: (CGContext) -> Void
    ) -> NSImage {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        draw(context)
        return NSImage(
            cgImage: context.makeImage()!,
            size: NSSize(width: width, height: height)
        )
    }

    private func alpha(at point: CGPoint, in image: NSImage) throws -> UInt8 {
        let cgImage = try XCTUnwrap(image.cgImagePreservingBacking())
        let pixel = try XCTUnwrap(cgImage.cropping(to: CGRect(
            x: point.x,
            y: point.y,
            width: 1,
            height: 1
        )))
        var rgba = [UInt8](repeating: 0, count: 4)
        let drewPixel = rgba.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(
                data: bytes.baseAddress,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return false
            }
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        XCTAssertTrue(drewPixel)
        return rgba[3]
    }
}
