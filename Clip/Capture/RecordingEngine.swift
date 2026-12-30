import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

enum ScreenRecordingFormat: String, CaseIterable {
    case mp4
    case gif

    var fileExtension: String { rawValue }

    var displayName: String {
        switch self {
        case .mp4: return L10n.recordingFormatMP4
        case .gif: return L10n.recordingFormatGIF
        }
    }
}

enum RecordingSavePreference: String, CaseIterable {
    case manual
    case gif
    case mp4

    var displayName: String {
        switch self {
        case .manual: return L10n.recordingFormatManual
        case .gif: return L10n.recordingFormatGIF
        case .mp4: return L10n.recordingFormatMP4
        }
    }

    var format: ScreenRecordingFormat? {
        switch self {
        case .manual: return nil
        case .gif: return .gif
        case .mp4: return .mp4
        }
    }
}

typealias RecordingProgressCallback = (_ seconds: Int) -> Void
/// Both are set when recording broke off but the part before it was kept.
typealias RecordingCompletionCallback = (_ url: URL?, _ error: Error?) -> Void

final class RecordingEngine: NSObject {
    enum State {
        case idle
        case recording
        case paused
        case stopping
    }

    private(set) var state: State = .idle
    /// `onCompletion` has run for this take. Stopping while the stream is
    /// still starting can otherwise report twice. Main thread only.
    private var completed = false

    private let fps: Int
    private let recordingQueue = DispatchQueue(label: "clip.recording")

    private var sourceRect: CGRect = .zero
    private var shape: WindowShapeMask?
    private var stream: SCStream?
    private var streamOutput: RecordingStreamOutput?
    private var writer: RecordingWriter?
    /// The newest picture that arrived during a pause. Touched only on
    /// `recordingQueue`.
    private var pausedFrame: CVPixelBuffer?
    private var stopTime = CMTime.invalid
    private let captureActive = LockedFlag()
    private let capturePaused = LockedFlag()
    private let pausedDuration = LockedTimeInterval()

    private var progressTimer: Timer?
    private var elapsedSeconds = 0
    private var pauseStartTime: Date?
    private var totalPausedDuration: TimeInterval = 0

    var onProgress: RecordingProgressCallback?
    var onCompletion: RecordingCompletionCallback?
    var onPauseChanged: ((Bool) -> Void)?

    init(fps: Int = 30) {
        self.fps = fps
    }

    func startRecording(
        rect: NSRect,
        screen: NSScreen,
        shape: WindowShapeMask? = nil,
        excludeWindowNumbers: [CGWindowID] = []
    ) {
        guard state == .idle else { return }
        completed = false
        guard rect.width > 0, rect.height > 0 else {
            fail(RecordingError.invalidSelection)
            return
        }

        self.state = .recording
        self.totalPausedDuration = 0
        self.pauseStartTime = nil
        self.captureActive.set(true)
        self.capturePaused.set(false)
        self.pausedDuration.set(0)
        self.shape = shape

        sourceRect = CGRect(
            x: rect.minX - screen.frame.minX,
            y: screen.frame.maxY - rect.maxY,
            width: rect.width,
            height: rect.height
        )

        Task { @MainActor [weak self] in
            await self?.beginCapture(
                screen: screen,
                excludeWindowNumbers: excludeWindowNumbers
            )
        }
    }

    func pauseRecording() {
        guard state == .recording else { return }
        state = .paused
        pauseStartTime = Date()
        capturePaused.set(true)
        DispatchQueue.main.async { [weak self] in
            self?.progressTimer?.invalidate()
            self?.progressTimer = nil
            self?.onPauseChanged?(true)
        }
    }

    func resumeRecording() {
        guard state == .paused else { return }
        if let pauseStartTime {
            totalPausedDuration += Date().timeIntervalSince(pauseStartTime)
            pausedDuration.set(totalPausedDuration)
            self.pauseStartTime = nil
        }
        state = .recording
        capturePaused.set(false)
        // Whatever changed during the pause must show now, even if the
        // screen stays still from here on.
        let resumeTime = adjustedTime(Self.now)
        recordingQueue.async { [weak self] in
            guard let self, self.captureActive.get(), let frame = self.pausedFrame else { return }
            self.pausedFrame = nil
            self.keep(self.writer?.append(frame, at: resumeTime))
        }
        DispatchQueue.main.async { [weak self] in
            self?.startProgressTimer()
            self?.onPauseChanged?(false)
        }
    }

    func stopRecording() {
        guard state == .recording || state == .paused else { return }
        state = .stopping
        let currentPause = pauseStartTime.map { Date().timeIntervalSince($0) } ?? 0
        stopTime = adjustedTime(Self.now) - CMTime(seconds: currentPause, preferredTimescale: 1_000_000)
        captureActive.set(false)
        capturePaused.set(false)
        DispatchQueue.main.async { [weak self] in
            self?.progressTimer?.invalidate()
            self?.progressTimer = nil
        }
        Task { @MainActor [weak self] in
            await self?.finalizeCapture()
        }
    }

    @MainActor
    private func beginCapture(
        screen: NSScreen,
        excludeWindowNumbers: [CGWindowID]
    ) async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard captureActive.get() else { return }

            let screenID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            guard let display = content.displays.first(where: { $0.displayID == screenID }) ?? content.displays.first else {
                fail(RecordingError.noDisplay)
                return
            }

            let excludedWindows = excludeWindowNumbers.compactMap { windowID in
                content.windows.first(where: { $0.windowID == windowID })
            }
            let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)

            let scale = max(screen.backingScaleFactor, 1)
            let (pixelWidth, pixelHeight) = VideoEncodingSettings.evenDimensions(
                width: sourceRect.width * scale,
                height: sourceRect.height * scale
            )

            let config = SCStreamConfiguration()
            config.sourceRect = sourceRect
            config.width = pixelWidth
            config.height = pixelHeight
            config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
            config.showsCursor = true
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.scalesToFit = false
            // Frames go to the encoder as the stream's own buffers; a deeper
            // pool keeps the stream delivering while VideoToolbox still
            // holds a burst of them.
            config.queueDepth = 6
            if #available(macOS 14.0, *) {
                config.colorSpaceName = CGColorSpace.sRGB
            }

            writer = try RecordingWriter(
                url: Self.makeOutputURL(),
                width: pixelWidth,
                height: pixelHeight,
                fps: fps,
                shape: shape
            )
            guard captureActive.get() else {
                cleanupTemporaryOutput()
                return
            }

            let output = RecordingStreamOutput()
            output.onFrame = { [weak self] pixelBuffer, presentationTime in
                self?.handleFrame(pixelBuffer: pixelBuffer, presentationTime: presentationTime)
            }
            output.onStopped = { [weak self] in
                self?.stopRecording()
            }
            streamOutput = output

            let stream = SCStream(filter: filter, configuration: config, delegate: output)
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: recordingQueue)
            guard captureActive.get() else {
                cleanupTemporaryOutput()
                return
            }
            try await stream.startCapture()
            guard captureActive.get() else {
                // Stopped while the stream was starting; nobody else holds it.
                try? await stream.stopCapture()
                return
            }
            self.stream = stream
            DispatchQueue.main.async { [weak self] in
                self?.elapsedSeconds = 0
                self?.onProgress?(0)
                self?.startProgressTimer()
            }
        } catch {
            // Stopped meanwhile: finalizeCapture owns the writer and reports.
            guard captureActive.get() else { return }
            fail(error)
        }
    }

    /// ScreenCaptureKit stamps frames with the host clock.
    private static var now: CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }

    private func handleFrame(pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        guard captureActive.get() else { return }
        if capturePaused.get() {
            pausedFrame = pixelBuffer
        } else {
            keep(writer?.append(pixelBuffer, at: adjustedTime(presentationTime)))
        }
    }

    private func keep(_ stillWriting: Bool?) {
        guard stillWriting == false else { return }
        // Disk full or encoder failure: stop now and keep what was written,
        // instead of counting on and failing at the end.
        DispatchQueue.main.async { [weak self] in self?.stopRecording() }
    }

    private func adjustedTime(_ time: CMTime) -> CMTime {
        let totalPausedDuration = pausedDuration.get()
        guard totalPausedDuration > 0 else { return time }
        return CMTimeSubtract(
            time,
            CMTimeMakeWithSeconds(totalPausedDuration, preferredTimescale: time.timescale)
        )
    }

    @MainActor
    private func finalizeCapture() async {
        if let stream {
            try? await stream.stopCapture()
            self.stream = nil
        }
        streamOutput = nil
        recordingQueue.sync {}

        guard let writer else {
            fail(RecordingError.noFrames)
            return
        }
        let error = await writer.finish(at: stopTime)
        pausedFrame = nil
        guard writer.hasFrames else {
            fail(error ?? RecordingError.noFrames)
            return
        }
        self.writer = nil
        complete(writer.url, error)
    }

    private func complete(_ url: URL?, _ error: Error?) {
        state = .idle
        guard !completed else { return }
        completed = true
        onCompletion?(url, error)
    }

    private func startProgressTimer() {
        progressTimer?.invalidate()
        // `.common` so the HUD clock keeps ticking while a menu is open.
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.elapsedSeconds += 1
            self.onProgress?(self.elapsedSeconds)
        }
        RunLoop.main.add(timer, forMode: .common)
        progressTimer = timer
    }

    func fail(_ error: Error) {
        captureActive.set(false)
        capturePaused.set(false)
        recordingQueue.sync {}
        cleanupTemporaryOutput()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.progressTimer?.invalidate()
            self.progressTimer = nil
            self.complete(nil, error)
        }
    }

    private func cleanupTemporaryOutput() {
        writer?.discard()
        writer = nil
        pausedFrame = nil
    }

    static let temporaryFilePrefix = "clip-recording-"

    /// True while the process that is writing or saving this take still runs,
    /// such as a second copy of Clip. A process that started after the file
    /// was made only reuses the number.
    static func belongsToRunningProcess(_ url: URL) -> Bool {
        // clip-recording-<date>-<time>-<pid>-<token>.mp4
        let parts = url.lastPathComponent.dropFirst(temporaryFilePrefix.count).split(separator: "-")
        guard parts.count > 3, let pid = pid_t(parts[2]), pid != getpid() else { return false }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              let created = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate else { return false }
        return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec)) <= created
    }

    static func makeOutputURL() -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let date = formatter.string(from: Date())
        let token = ProcessInfo.processInfo.globallyUniqueString
            .replacingOccurrences(of: "/", with: "-")
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("\(temporaryFilePrefix)\(date)-\(getpid())-\(token).mp4")
    }

    enum RecordingError: LocalizedError {
        case invalidSelection
        case noDisplay
        case noFrames
        case writerSetupFailed

        var errorDescription: String? {
            switch self {
            case .invalidSelection: return "The selected recording area is empty"
            case .noDisplay: return "Could not find the selected display"
            case .noFrames: return "No video frames were recorded"
            case .writerSetupFailed: return "Could not prepare the recording writer"
            }
        }
    }
}

private final class RecordingStreamOutput: NSObject, SCStreamOutput, SCStreamDelegate {
    var onFrame: ((CVPixelBuffer, CMTime) -> Void)?
    var onStopped: (() -> Void)?

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let pixelBuffer = sampleBuffer.imageBuffer else { return }
        onFrame?(pixelBuffer, CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            self?.onStopped?()
        }
    }
}
/// Thread-safe boolean shared between the main thread and the sample queues.
private final class LockedFlag {
    private var value: Bool
    private let lock = NSLock()

    init(_ value: Bool = false) {
        self.value = value
    }

    func get() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Bool) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}

private final class LockedTimeInterval {
    private var value: TimeInterval = 0
    private let lock = NSLock()

    func get() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: TimeInterval) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}
