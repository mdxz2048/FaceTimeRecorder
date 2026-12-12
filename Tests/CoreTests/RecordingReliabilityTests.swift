import Foundation
import XCTest

final class RecordingReliabilityTests: XCTestCase {
    private var root: URL!
    private var movie: URL { root.appendingPathComponent("test.mp4") }
    private var reserve: URL { root.appendingPathComponent("finish.reserve") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testRetryContinuesAfterRepeatedFailuresAndStopsOnDelivery() {
        var recovery = AudioRecovery()
        XCTAssertFalse(recovery.tick(enabled: true, active: true, frames: 12))
        for _ in 0..<4 { XCTAssertFalse(recovery.tick(enabled: true, active: true, frames: 12)) }
        XCTAssertTrue(recovery.tick(enabled: true, active: true, frames: 12))
        for _ in 0..<40 {
            let ticks = (0..<5).map { _ in recovery.tick(enabled: true, active: true, frames: nil) }
            XCTAssertTrue(ticks.contains(true))
        }
        for count in 1...20 {
            XCTAssertFalse(recovery.tick(enabled: true, active: true, frames: UInt64(count)))
        }
    }

    func testPausedStoppedOrDisabledNeverRequestRecovery() {
        var recovery = AudioRecovery()
        for _ in 0..<10 {
            XCTAssertFalse(recovery.tick(enabled: true, active: false, frames: nil))
            XCTAssertFalse(recovery.tick(enabled: false, active: true, frames: nil))
        }
        XCTAssertTrue(recovery.tick(enabled: true, active: true, frames: nil))
    }

    func testMissingRemoteStillProducesPlayableFileWithExplicitReview() throws {
        var clock = 0.0
        let pipeline = try DurablePipeline(root: root, output: movie, video: false,
                                           remote: true, mic: true, clock: { clock })
        clock = 1
        pipeline.audio(Array(repeating: 0.02, count: 96_000), rate: 48000, remote: false)
        pipeline.drainCapture()
        try pipeline.finish()
        XCTAssertEqual(pipeline.snapshot.reviewMessage, "对方声音未收到音频数据。")
        try DurablePipeline.validate(movie, duration: 1, video: false, audioTracks: 3)
    }

    func testZeroPacketsAreNotRealSignal() throws {
        var clock = 0.0
        let pipeline = try DurablePipeline(root: root, output: movie, video: false,
                                           remote: true, mic: false, clock: { clock })
        clock = 1
        pipeline.audio(Array(repeating: 0, count: 96_000), rate: 48000, remote: true)
        pipeline.drainCapture()
        try pipeline.finish()
        XCTAssertEqual(pipeline.snapshot.reviewMessage, "对方声音全程未检测到声音。")
    }

    func testMicOnlyAndStorageWarningRecovery() throws {
        var clock = 0.0
        var free: Int64 = 1024 * 1024 * 1024
        let pipeline = try DurablePipeline(root: root, output: movie, video: false,
                                           remote: false, mic: true, clock: { clock }, space: { _ in free })
        clock = 11
        pipeline.poll()
        XCTAssertNotNil(pipeline.snapshot.warning)
        XCTAssertTrue(pipeline.snapshot.audioWarning?.hasPrefix("麦克风已连续") == true)
        free *= 4
        pipeline.audio(Array(repeating: 0.02, count: 9600), rate: 48000, remote: false)
        pipeline.poll()
        XCTAssertNil(pipeline.snapshot.audioWarning)
        XCTAssertNil(pipeline.snapshot.warning)
        pipeline.abortStartup()
    }

    func testGapIsReportedAfterRecoveryButPauseDoesNotCount() throws {
        var clock = 0.0
        let pipeline = try DurablePipeline(root: root, output: movie, video: false,
                                           remote: true, mic: false, clock: { clock })
        let samples = [Float](repeating: 0.02, count: 9600)
        clock = 0.1
        pipeline.audio(samples, rate: 48000, remote: true)
        pipeline.setPaused(true)
        clock = 100
        pipeline.poll()
        XCTAssertNil(pipeline.snapshot.audioWarning)
        pipeline.setPaused(false)
        clock = 111
        pipeline.poll()
        XCTAssertNotNil(pipeline.snapshot.audioWarning)
        pipeline.audio(samples, rate: 48000, remote: true)
        pipeline.poll()
        XCTAssertNil(pipeline.snapshot.audioWarning)
        try pipeline.finish()
        XCTAssertTrue(pipeline.snapshot.reviewMessage?.contains("中断") == true)
    }

    func testFailedStartupRemovesReserveAndOnlyOwnEmptyOutput() throws {
        let pipeline = try DurablePipeline(root: root, output: movie, video: true, remote: true, mic: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: reserve.path))
        pipeline.abortStartup()
        XCTAssertFalse(FileManager.default.fileExists(atPath: reserve.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: movie.path))

        let second = try DurablePipeline(root: root, output: movie, video: true, remote: true, mic: false)
        try FileManager.default.removeItem(at: movie)
        try Data().write(to: movie)
        second.abortStartup()
        XCTAssertTrue(FileManager.default.fileExists(atPath: movie.path))
    }

    func testFailedInitializationDoesNotClobberExistingMovie() throws {
        let original = Data("original".utf8)
        try original.write(to: movie)
        XCTAssertThrowsError(try DurablePipeline(root: root, output: movie, video: true, remote: true, mic: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: reserve.path))
        XCTAssertEqual(try Data(contentsOf: movie), original)
    }

    func testProbeMustBeInstalledNextToEncoder() throws {
        XCTAssertTrue(MediaMuxer.environmentIssue(ffmpeg: nil)?.contains("ffmpeg") == true)
        let encoder = root.appendingPathComponent("custom-ffmpeg")
        try FileManager.default.createSymbolicLink(atPath: encoder.path, withDestinationPath: "/usr/bin/true")
        XCTAssertTrue(MediaMuxer.environmentIssue(ffmpeg: encoder.path)?.contains("ffprobe") == true)
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("ffprobe").path,
                                                   withDestinationPath: "/usr/bin/true")
        XCTAssertNil(MediaMuxer.environmentIssue(ffmpeg: encoder.path))
    }

    func testVideoErrorTriggersEarlyStopWithoutFailingAudioOnlyMode() throws {
        let pipeline = try DurablePipeline(root: root, output: movie, video: true, remote: true, mic: true)
        pipeline.videoInterrupted("断开")
        XCTAssertTrue(pipeline.snapshot.stopReason?.contains("画面采集中断") == true)
        XCTAssertNotNil(pipeline.snapshot.reviewMessage)
        pipeline.abortStartup()
        let audio = try DurablePipeline(root: root, output: movie, video: false, remote: true, mic: true)
        audio.videoInterrupted("断开")
        XCTAssertNil(audio.snapshot.stopReason)
        audio.abortStartup()
    }
}

extension RecordingReliabilityTests {
    func testStoppingWaitsForInFlightRebuild() {
        let watchdog = RecoveryWatchdog()
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let stopping = DispatchSemaphore(value: 0)
        let stopped = DispatchSemaphore(value: 0)
        watchdog.start(interval: .milliseconds(10)) {
            started.signal()
            _ = release.wait(timeout: .now() + 3)
        }
        XCTAssertEqual(started.wait(timeout: .now() + 2), .success)
        DispatchQueue.global().async {
            stopping.signal()
            watchdog.stop()
            stopped.signal()
        }
        XCTAssertEqual(stopping.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(stopped.wait(timeout: .now() + 0.05), .timedOut)
        release.signal()
        XCTAssertEqual(stopped.wait(timeout: .now() + 2), .success)
    }

    func testNoFirstVideoFrameTriggersStop() throws {
        var clock = 0.0
        let pipeline = try DurablePipeline(root: root, output: movie, video: true,
                                           remote: false, mic: true, clock: { clock })
        clock = 12
        pipeline.poll()
        XCTAssertNil(pipeline.snapshot.stopReason)
        pipeline.videoStarted()
        clock = 22
        pipeline.poll()
        XCTAssertTrue(pipeline.snapshot.stopReason?.contains("首帧") == true)
        pipeline.abortStartup()
    }
}
