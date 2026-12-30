import AVFoundation
import XCTest
@testable import Clip

/// A take must survive, and last as long as the recording did.
final class RecordingKeepTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("clip-keep-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testAStillEndingIsKept() async throws {
        let (url, error) = try await record(times: (0..<30).map { Double($0) / 30 }, end: 6)
        XCTAssertNil(error)
        let length = try await AVURLAsset(url: url).load(.duration).seconds
        XCTAssertEqual(length, 6, accuracy: 0.05)
    }

    func testAScreenThatNeverChangesIsKept() async throws {
        let (url, _) = try await record(times: [0], end: 4)
        let length = try await AVURLAsset(url: url).load(.duration).seconds
        XCTAssertEqual(length, 4, accuracy: 0.05)
    }

    func testLongStillStretchesDoNotBreakTheFile() async throws {
        let (url, error) = try await record(times: [0, 0.1, 25, 25.1, 70], end: 100)
        XCTAssertNil(error)
        let length = try await AVURLAsset(url: url).load(.duration).seconds
        XCTAssertEqual(length, 100, accuracy: 0.05)
    }

    /// Motion, then a frame a second, then motion: the pattern that broke
    /// fragmented files while the encoder still used B-frames.
    func testMixedMotionAndStillnessDoesNotBreakTheFile() async throws {
        let motion = (0..<30).map { Double($0) / 30 }
        let still = (1...12).map { 1 + Double($0) * 1.0007 }
        let times = motion + still + (0..<150).map { 13.3 + Double($0) / 30 } + still.map { $0 + 17.4 }
        let (url, error) = try await record(times: times, end: 32)
        XCTAssertNil(error)
        let length = try await AVURLAsset(url: url).load(.duration).seconds
        XCTAssertEqual(length, 32, accuracy: 0.05)
    }

    /// A killed app leaves an unfinished file; the next launch must be able to play it.
    func testAnUnfinishedTakeIsPlayable() async throws {
        let writer = try makeWriter()
        for index in 0..<120 {
            let frame = try RecordingFixture.buffer(gray: UInt8(index), width: 64, height: 48)
            writer.append(frame, at: CMTime(seconds: Double(index) / 4, preferredTimescale: 600))
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let copy = folder.appendingPathComponent("copy.mp4")
        try FileManager.default.copyItem(at: writer.url, to: copy)
        let playable = await AppDelegate.isPlayable(copy)
        XCTAssertTrue(playable)
        writer.discard()
    }

    func testTimestampsThatGoBackDoNotBreakTheFile() async throws {
        let (url, error) = try await record(times: [0, 0.1, 0.2, 0.15, 0.2, 0.3], end: 1)
        XCTAssertNil(error)
        let playable = await AppDelegate.isPlayable(url)
        XCTAssertTrue(playable)
    }

    func testStoppingBeforeAnyFrameLeavesNothingToSave() async throws {
        let writer = try makeWriter()
        let error = await writer.finish(at: CMTime(seconds: 1, preferredTimescale: 600))
        XCTAssertNil(error)
        XCTAssertFalse(writer.hasFrames)
        writer.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: writer.url.path))
    }

    func testGIFOfAMostlyStillTakeLastsAsLong() async throws {
        let (url, _) = try await record(times: (0..<30).map { Double($0) / 30 } + [8], end: 10)
        let gif = folder.appendingPathComponent("a.gif")
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            RecordingExporter.exportGIF(from: url, to: gif) { done.resume(with: $0) }
        }
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(gif as CFURL, nil))
        let total = (0..<CGImageSourceGetCount(source)).reduce(0.0) { sum, index in
            let all = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let one = all?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            return sum + (one?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? 0)
        }
        XCTAssertEqual(total, 10, accuracy: 0.1)
    }

    // MARK: Ending once

    @MainActor
    func testATakeReportsItsEndOnce() async throws {
        let engine = RecordingEngine()
        var ends = 0
        engine.onCompletion = { _, _ in ends += 1 }
        engine.fail(RecordingEngine.RecordingError.noFrames)
        engine.fail(RecordingEngine.RecordingError.noDisplay)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(ends, 1)
    }

    /// A second copy of Clip must not "recover" what the first is recording.
    func testATakeOfARunningProcessIsNotAnOrphan() throws {
        XCTAssertFalse(RecordingEngine.belongsToRunningProcess(RecordingEngine.makeOutputURL()), "our own")
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/bin/sleep")
        other.arguments = ["60"]
        try other.run()
        let take = folder.appendingPathComponent("clip-recording-20261229-101500-\(other.processIdentifier)-A1B2C3D4-1-2.mp4")
        try Data().write(to: take)
        XCTAssertTrue(RecordingEngine.belongsToRunningProcess(take))
        // Made before that process started: the number was reused.
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: take.path)
        XCTAssertFalse(RecordingEngine.belongsToRunningProcess(URL(fileURLWithPath: take.path)))
        try FileManager.default.setAttributes([.creationDate: Date()], ofItemAtPath: take.path)
        other.terminate()
        other.waitUntilExit()
        XCTAssertFalse(RecordingEngine.belongsToRunningProcess(URL(fileURLWithPath: take.path)))
        let old = folder.appendingPathComponent("clip-recording-20261229-101500-A1B2C3D4-1111-2222.mp4")
        try Data().write(to: old)
        XCTAssertFalse(RecordingEngine.belongsToRunningProcess(old), "named by 0.14.1 or earlier")
    }

    @MainActor
    func testQuittingCanWaitForAnImageBeingSaved() {
        let image = NSImage(size: NSSize(width: 300, height: 300), flipped: false) {
            NSColor.orange.setFill(); $0.fill(); return true
        }
        let idle = expectation(description: "idle")
        var saved = false
        ImageOutputEncoder.encodeAsync(image: image, quality: .original) { _ in saved = true }
        XCTAssertFalse(ImageOutputEncoder.isIdle)
        ImageOutputEncoder.whenIdle { XCTAssertTrue(saved); idle.fulfill() }
        wait(for: [idle], timeout: 10)
        XCTAssertTrue(ImageOutputEncoder.isIdle)
    }

    // MARK: Saving

    func testAnUnusableFolderFallsBackInsteadOfLosingTheTake() throws {
        let take = folder.appendingPathComponent("take.mp4")
        try Data("take".utf8).write(to: take)
        let blocked = folder.appendingPathComponent("file")
        try Data().write(to: blocked) // a file where the folder should be
        XCTAssertNil(AppDelegate.move(take, intoFirstUsable: [blocked]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: take.path))
        let spare = folder.appendingPathComponent("spare")
        let saved = try XCTUnwrap(AppDelegate.move(take, intoFirstUsable: [blocked, spare]))
        XCTAssertEqual(saved.deletingLastPathComponent().path, spare.path)
        XCTAssertEqual(try Data(contentsOf: saved), Data("take".utf8))
    }

    func testReplacingAFileKeepsTheOldOneWhenTheNewOneIsMissing() throws {
        let old = folder.appendingPathComponent("old.mp4"), new = folder.appendingPathComponent("new.mp4")
        try Data("old".utf8).write(to: old)
        XCTAssertThrowsError(try SaveDestination.move(new, to: old))
        XCTAssertEqual(try Data(contentsOf: old), Data("old".utf8))
        try Data("new".utf8).write(to: new)
        try SaveDestination.move(new, to: old)
        XCTAssertEqual(try Data(contentsOf: old), Data("new".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["old.mp4"])
    }

    /// Records a small, mostly still area of the real screen. Needs Screen
    /// Recording for the test runner: `CLIP_LIVE_CAPTURE=1`.
    @MainActor
    func testLiveRecordingLastsAsLongAsItRan() async throws {
        guard ProcessInfo.processInfo.environment["CLIP_LIVE_CAPTURE"] != nil else { throw XCTSkip("live capture off") }
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let engine = RecordingEngine()
        let rect = NSRect(x: screen.frame.minX + 200, y: screen.frame.maxY - 20, width: 80, height: 16)
        let started = expectation(description: "started"), ended = expectation(description: "ended")
        started.assertForOverFulfill = false
        var result: (URL?, Error?)
        engine.onProgress = { _ in started.fulfill() }
        engine.onCompletion = { result = ($0, $1); ended.fulfill() }
        engine.startRecording(rect: rect, screen: screen)
        await fulfillment(of: [started], timeout: 10)
        let run = Double(ProcessInfo.processInfo.environment["CLIP_LIVE_SECONDS"] ?? "") ?? 2
        try await Task.sleep(nanoseconds: UInt64(run * 1_000_000_000))
        engine.pauseRecording()
        try await Task.sleep(nanoseconds: 1_500_000_000)
        engine.resumeRecording()
        try await Task.sleep(nanoseconds: 2_000_000_000)
        engine.stopRecording()
        await fulfillment(of: [ended], timeout: 10)
        XCTAssertNil(result.1)
        let url = try XCTUnwrap(result.0)
        defer { try? FileManager.default.removeItem(at: url) }
        let length = try await AVURLAsset(url: url).load(.duration).seconds
        print("LIVE length \(length)")
        XCTAssertEqual(length, run + 2, accuracy: 0.4)
    }

    private func makeWriter() throws -> RecordingWriter {
        try RecordingWriter(url: folder.appendingPathComponent("\(UUID().uuidString).mp4"), width: 64, height: 48, fps: 30)
    }

    private func record(times: [Double], end: Double) async throws -> (URL, Error?) {
        let writer = try makeWriter()
        for (index, time) in times.enumerated() {
            let frame = try RecordingFixture.buffer(gray: UInt8(index * 7 % 255), width: 64, height: 48)
            XCTAssertTrue(writer.append(frame, at: CMTime(seconds: 100 + time, preferredTimescale: 600)))
            try await Task.sleep(nanoseconds: 4_000_000)
        }
        let error = await writer.finish(at: CMTime(seconds: 100 + end, preferredTimescale: 600))
        XCTAssertTrue(writer.hasFrames)
        return (writer.url, error)
    }
}
