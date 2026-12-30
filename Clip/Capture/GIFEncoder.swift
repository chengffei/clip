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
    private var file: FileHandle?
    /// ImageIO holds every frame of a GIF until finalize, about 17 MB for
    /// each 1600 × 1000 one, so a long take is encoded as several GIFs that
    /// are joined in the file as they finish. A take that fits in one segment
    /// comes out exactly as ImageIO wrote it.
    private var segment: (destination: CGImageDestination, data: NSMutableData)?
    private var segmentBytes = 0
    private var segmentsWritten = 0
    private var failed = false
    private let maxSegmentBytes: Int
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

    /// `maxSegmentBytes` counts raw pixels; encoding takes up to three times that.
    init(url: URL, fps: Int, shape: WindowShapeMask? = nil, maxSegmentBytes: Int = 256 * 1_048_576) {
        self.maxSegmentBytes = maxSegmentBytes
        self.shape = shape
        slotsPerSecond = Double(min(max(fps, 1), 15))
        gifProperties = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0,
            ] as [CFString: Any]
        ]

        FileManager.default.createFile(atPath: url.path, contents: nil)
        file = try? FileHandle(forWritingTo: url)
    }

    private func openSegment() -> CGImageDestination? {
        if let segment { return segment.destination }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, Int.max, nil)
        else { return nil }
        CGImageDestinationSetProperties(destination, gifProperties as CFDictionary)
        segment = (destination, data)
        return destination
    }

    /// Encodes the open segment and appends it to the file.
    private func closeSegment() {
        guard let segment else { return }
        self.segment = nil
        segmentBytes = 0
        guard CGImageDestinationFinalize(segment.destination), let file,
              let part = segmentsWritten == 0
                ? Self.withoutTrailer(segment.data as Data)
                : Self.framesOnly(segment.data as Data),
              (try? file.write(contentsOf: part)) != nil
        else {
            failed = true
            return
        }
        segmentsWritten += 1
    }

    private static let trailer: UInt8 = 0x3B

    private static func withoutTrailer(_ gif: Data) -> Data? {
        gif.last == trailer ? gif.dropLast() : nil
    }

    /// The frames of a GIF without its header, for appending to another of
    /// the same size. Its shared color table goes along with every frame.
    static func framesOnly(_ gif: Data) -> Data? {
        let bytes = [UInt8](gif)
        guard bytes.count > 13 else { return nil }
        func tableSize(_ flags: UInt8) -> Int { flags & 0x80 == 0 ? 0 : 3 << (Int(flags & 7) + 1) }
        /// The index after a chain of data blocks starting at `index`.
        func endOfBlocks(_ index: Int) -> Int? {
            var index = index
            while index < bytes.count {
                let length = Int(bytes[index])
                index += length + 1
                if length == 0 { return index }
            }
            return nil
        }
        let shared = 13..<(13 + tableSize(bytes[10]))
        var out = Data(capacity: bytes.count)
        var index = shared.upperBound
        while index < bytes.count {
            switch bytes[index] {
            case 0x21: // extension; the application one holds the loop count
                guard index + 2 < bytes.count, let end = endOfBlocks(index + 2) else { return nil }
                if bytes[index + 1] != 0xFF { out.append(contentsOf: bytes[index..<end]) }
                index = end
            case 0x2C: // frame: descriptor, color table, code size, data
                guard index + 9 < bytes.count else { return nil }
                let flags = bytes[index + 9]
                let own = tableSize(flags)
                guard let end = endOfBlocks(index + 10 + own + 1) else { return nil }
                if own == 0, !shared.isEmpty {
                    out.append(contentsOf: bytes[index..<(index + 9)])
                    out.append(flags & 0x40 | 0x80 | bytes[10] & 7)
                    out.append(contentsOf: bytes[shared])
                    out.append(contentsOf: bytes[(index + 10)..<end])
                } else {
                    out.append(contentsOf: bytes[index..<end])
                }
                index = end
            case trailer:
                return out
            default:
                return nil
            }
        }
        return nil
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
        guard !failed else { return }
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

        // Cap the long edge; GIFs are a preview format and do not need 2× pixels.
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

        let frameBytes = outputWidth * outputHeight * 4
        if segmentBytes + frameBytes > maxSegmentBytes { closeSegment() }
        guard let destination = openSegment() else {
            failed = true
            return
        }
        segmentBytes += frameBytes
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

        guard frameCount > 0 else { return false }
        closeSegment()
        defer { file = nil }
        guard !failed, let file else { return false }
        return (try? file.write(contentsOf: Data([Self.trailer]))) != nil && (try? file.close()) != nil
    }
}
