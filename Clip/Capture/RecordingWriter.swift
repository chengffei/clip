import AVFoundation
import CoreMedia
import CoreVideo

/// Writes one take to an MP4. Not thread-safe: the engine calls it from its
/// recording queue, and `finish` only once that queue is idle.
final class RecordingWriter {
    let url: URL
    private(set) var hasFrames = false

    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let shapeRenderer: WindowShapeFrameRenderer?
    private let frameDuration: CMTime
    private var lastTime = CMTime.invalid
    private var lastFrame: CVPixelBuffer?

    init(url: URL, width: Int, height: Int, fps: Int, shape: WindowShapeMask? = nil) throws {
        self.url = url
        frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
        shapeRenderer = shape.map { WindowShapeFrameRenderer(shape: $0, width: width, height: height) }
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        // Index the file as it grows, so a crash or a full disk leaves a take
        // that still plays. A normal finish rewrites it as a plain MP4.
        writer.movieFragmentInterval = CMTime(value: 10, timescale: 1)
        input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: VideoEncodingSettings.outputSettings(width: width, height: height, fps: fps)
        )
        input.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        guard writer.canAdd(input) else { throw RecordingEngine.RecordingError.writerSetupFailed }
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? RecordingEngine.RecordingError.writerSetupFailed
        }
    }

    /// Returns false once the writer has failed and no more frames can be kept.
    @discardableResult
    func append(_ pixelBuffer: CVPixelBuffer, at time: CMTime) -> Bool {
        guard writer.status == .writing else { return false }
        // Kept even when this frame cannot be written: it is what the screen
        // still shows when recording stops.
        lastFrame = pixelBuffer
        return write(pixelBuffer, at: time)
    }

    private func write(_ pixelBuffer: CVPixelBuffer, at time: CMTime) -> Bool {
        // A frame captured before a pause can arrive after it; a timestamp
        // that does not advance would fail the whole file.
        guard input.isReadyForMoreMediaData, !lastTime.isValid || time > lastTime else { return true }
        var frame = pixelBuffer
        if let shapeRenderer {
            // Drop a frame rather than let one with the background through.
            guard let pool = adaptor.pixelBufferPool,
                  let shaped = shapeRenderer.render(pixelBuffer, pool: pool) else { return true }
            frame = shaped
        }
        if !lastTime.isValid { writer.startSession(atSourceTime: time) }
        guard adaptor.append(frame, withPresentationTime: time) else { return writer.status == .writing }
        lastTime = time
        hasFrames = true
        return true
    }

    /// Ends the file at `end`. ScreenCaptureKit sends nothing while the
    /// screen is still, so the last picture is written once more; otherwise
    /// the take would stop at the last change. Returns the writer's error.
    func finish(at end: CMTime) async -> Error? {
        guard lastTime.isValid else { return writer.error }
        if writer.status == .writing, let lastFrame {
            let tail = end - frameDuration
            for _ in 0..<100 where !input.isReadyForMoreMediaData {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            _ = write(lastFrame, at: tail)
        }
        lastFrame = nil
        if writer.status == .writing {
            input.markAsFinished()
            writer.endSession(atSourceTime: max(end, lastTime + frameDuration))
            await writer.finishWriting()
        }
        return writer.error
    }

    func discard() {
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: url)
    }
}
