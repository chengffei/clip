import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Recordings have a variable frame rate (a still screen sends no frames), so
/// each GIF frame lasts until the next one instead of a fixed interval.
final class GIFEncoder {
    private let slotsPerSecond: Double
    private let gifProperties: [CFString: Any]
    private var destination: CGImageDestination?
    /// The newest frame of the current time slot, written once the next slot
    /// starts and its duration is known.
    private var pending: (buffer: CVPixelBuffer, slot: Int)?
    private var firstSlot = 0
    /// Centiseconds already written. GIF delays are whole centiseconds;
    /// rounding against the total keeps the error from adding up.
    private var writtenCentiseconds = 0
    private var frameCount = 0
    private let lock = NSLock()
    private let shape: WindowShapeMask?
    private var shapeCoverage: [UInt8]?
    /// Longest side of an exported GIF frame, in pixels.
    static let maxLongEdge = 1600

    init(url: URL, fps: Int, shape: WindowShapeMask? = nil) {
        self.shape = shape
        slotsPerSecond = Double(min(max(fps, 1), 15))
        gifProperties = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0,
            ] as [CFString: Any]
        ]

        destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.gif.identifier as CFString,
            Int.max,
            nil
        )
        if let destination {
            CGImageDestinationSetProperties(destination, gifProperties as CFDictionary)
        }
    }

    /// `time` is the frame's position in the recording, in seconds.
    func addFrame(_ pixelBuffer: CVPixelBuffer, at time: Double) {
        lock.lock()
        defer { lock.unlock() }

        let slot = Int((time * slotsPerSecond + 0.01).rounded(.down))
        if let pending, slot > pending.slot {
            write(pending.buffer, until: Double(slot))
        } else if pending == nil {
            firstSlot = slot
        }
        // Within a slot the newest frame wins, so the picture that stays on
        // screen before a still stretch is never the one dropped.
        pending = (pixelBuffer, max(slot, pending?.slot ?? slot))
    }

    private func write(_ pixelBuffer: CVPixelBuffer, until endSlot: Double) {
        guard let destination else { return }
        let end = Int(((endSlot - Double(firstSlot)) / slotsPerSecond * 100).rounded())
        let delay = max(2, end - writtenCentiseconds)
        writtenCentiseconds += delay

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        else { return }

        let bitmapInfo = CGImageAlphaInfo.noneSkipFirst.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue
        guard let sourceContext = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ), let sourceImage = sourceContext.makeImage() else {
            return
        }

        // ImageIO keeps every GIF frame in memory until finalize, so a long
        // Retina recording at native pixels ran into gigabytes. Cap the long
        // edge; GIFs are a preview format and do not need 2× pixels.
        let longEdge = max(width, height)
        let outputScale = longEdge > Self.maxLongEdge ? CGFloat(Self.maxLongEdge) / CGFloat(longEdge) : 1
        let outputWidth = max(1, Int((CGFloat(width) * outputScale).rounded()))
        let outputHeight = max(1, Int((CGFloat(height) * outputScale).rounded()))
        guard let ownedContext = CGContext(
            data: nil,
            width: outputWidth,
            height: outputHeight,
            bitsPerComponent: 8,
            bytesPerRow: outputWidth * 4,
            space: colorSpace,
            bitmapInfo: shape == nil ? bitmapInfo
                : CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return }
        ownedContext.interpolationQuality = .high
        ownedContext.draw(sourceImage, in: CGRect(x: 0, y: 0, width: outputWidth, height: outputHeight))
        clearOutsideShape(in: ownedContext)
        guard let ownedImage = ownedContext.makeImage() else { return }

        CGImageDestinationAddImage(destination, ownedImage, [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: Double(delay) / 100,
            ] as [CFString: Any]
        ] as CFDictionary)
        frameCount += 1
    }

    /// GIF pixels are either opaque or clear, so cut at half coverage.
    private func clearOutsideShape(in context: CGContext) {
        guard let shape, let data = context.data else { return }
        let count = context.width * context.height
        if shapeCoverage?.count != count {
            shapeCoverage = shape.coverage(width: context.width, height: context.height)
        }
        guard let shapeCoverage else { return }
        let pixels = data.bindMemory(to: UInt32.self, capacity: count)
        for index in 0..<count where shapeCoverage[index] < 128 {
            pixels[index] = 0
        }
    }

    /// `end` is the length of the recording in seconds.
    func finish(at end: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let pending {
            write(pending.buffer, until: max(end * slotsPerSecond, Double(pending.slot) + 1))
            self.pending = nil
        }

        guard let destination, frameCount > 0 else { return false }
        let ok = CGImageDestinationFinalize(destination)
        self.destination = nil
        return ok
    }
}
