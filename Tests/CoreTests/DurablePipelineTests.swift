import XCTest
import AVFoundation

final class DurablePipelineTests: XCTestCase {
    func testMinuteBoundaryAllTracksAndTailAreInMovie() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let output = root.appendingPathComponent("output.mp4")
        var clock = 0.0
        let pipeline = try DurablePipeline(root:root,output:output,video:true,remote:true,mic:true,clock:{clock})
        var pixel: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil,64,64,kCVPixelFormatType_32BGRA,nil,&pixel),kCVReturnSuccess)
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator:kCFAllocatorDefault,imageBuffer:pixel!,formatDescriptionOut:&format)
        for f in 0..<61*30 {
            clock = Double(f)/30
            var timing = CMSampleTimingInfo(duration:CMTime(value:1,timescale:30),presentationTimeStamp:CMTime(value:Int64(f),timescale:30),decodeTimeStamp:.invalid)
            var sample: CMSampleBuffer?
            CMSampleBufferCreateReadyWithImageBuffer(allocator:kCFAllocatorDefault,imageBuffer:pixel!,formatDescription:format!,sampleTiming:&timing,sampleBufferOut:&sample)
            pipeline.video(sample!)
            let audio = (0..<1600).flatMap { i -> [Float] in let v = Float(sin(Double(f*1600+i)*2*Double.pi*440/48000))*0.01; return [v,v] }
            clock += 1.0/30
            pipeline.audio(audio,rate:48000,remote:true)
            pipeline.audio(audio,rate:48000,remote:false)
            pipeline.drainCapture()
        }
        try pipeline.finish()
        XCTAssertEqual(pipeline.snapshot.savedSeconds,61,accuracy:0.1)
        XCTAssertFalse(FileManager.default.fileExists(atPath:root.appendingPathComponent("part-00000").path))
        try MediaMuxer.execute(["-v","error","-xerror","-i",output.path,"-map","0","-f","null","-"])
    }
    func testLowSpaceStopsAndFinishesTail() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        var clock = 0.0, free: Int64 = 3*1024*1024*1024
        let p = try DurablePipeline(root:root,output:root.appendingPathComponent("out.mp4"),video:false,remote:false,mic:true,clock:{clock},space:{_ in free})
        clock = 1
        p.audio([Float](repeating:0.01,count:48000*2),rate:48000,remote:false)
        p.drainCapture()
        free = 1024*1024*1024; p.poll()
        XCTAssertNotNil(p.snapshot.warning)
        free = 300*1024*1024; p.poll()
        XCTAssertNotNil(p.snapshot.stopReason)
        try p.finish()
        XCTAssertEqual(p.snapshot.savedSeconds,1,accuracy:0.05)
        XCTAssertFalse(FileManager.default.fileExists(atPath:root.appendingPathComponent("finish.reserve").path))
    }
    func testPauseResumeDoesNotInsertPausedTime() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var clock = 0.0
        let pipeline = try DurablePipeline(root: root, output: root.appendingPathComponent("out.mp4"),
                                          video: false, remote: false, mic: true, clock: { clock })
        let samples = [Float](repeating: 0.01, count: 48_000 * 2)
        clock = 1; pipeline.audio(samples, rate: 48_000, remote: false); pipeline.drainCapture()
        pipeline.setPaused(true)
        clock = 31; pipeline.audio(samples, rate: 48_000, remote: false); pipeline.drainCapture()
        pipeline.setPaused(false)
        clock = 32; pipeline.audio(samples, rate: 48_000, remote: false); pipeline.drainCapture()
        try pipeline.finish()
        XCTAssertEqual(pipeline.snapshot.savedSeconds, 2, accuracy: 0.01)
    }

    func testSaveFailureKeepsUncommittedRawAudio() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var clock = 0.0
        let out = root.appendingPathComponent("out.mp4")
        let pipeline = try DurablePipeline(root: root, output: out, video: false, remote: false,
                                          mic: true, clock: { clock })
        clock = 1
        pipeline.audio([Float](repeating: 0.01, count: 48_000 * 2), rate: 48_000, remote: false)
        pipeline.drainCapture()
        try FileManager.default.moveItem(at: out, to: root.appendingPathComponent("moved.mp4"))
        XCTAssertThrowsError(try pipeline.finish())
        XCTAssertEqual(pipeline.snapshot.savedSeconds, 0)
        let raw = root.appendingPathComponent("part-00000/microphone.wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: raw.path))
        XCTAssertEqual(try WAVReader.info(url: raw).durationSeconds, 1, accuracy: 0.001)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("failed").path))
    }
    func testDelayedFirstVideoFrameAndStaticTailMatchAudio() throws {
        try verifyVideoTail(interrupted: false)
    }

    func testInterruptedVideoPreservesPlayableTailWithWarning() throws {
        try verifyVideoTail(interrupted: true)
    }

    private func verifyVideoTail(interrupted: Bool) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var clock = 0.0
        let output = root.appendingPathComponent("out.mp4")
        let pipeline = try DurablePipeline(root: root, output: output, video: true,
                                          remote: false, mic: true, clock: { clock })
        clock = 1
        pipeline.audio([Float](repeating: 0.01, count: 48_000 * 2), rate: 48_000, remote: false)
        pipeline.drainCapture()
        var pixel: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &pixel), kCVReturnSuccess)
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixel!, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixel!, formatDescription: format!, sampleTiming: &timing, sampleBufferOut: &sample)
        clock = 1.75
        pipeline.video(sample!)
        pipeline.drainCapture()
        clock = 3
        pipeline.audio([Float](repeating: 0.01, count: 48_000 * 4), rate: 48_000, remote: false)
        pipeline.drainCapture()
        if interrupted { pipeline.videoInterrupted("测试中断") }
        try pipeline.finish()
        XCTAssertEqual(pipeline.snapshot.reviewMessage != nil, interrupted)
        try DurablePipeline.validate(output, duration: 3, video: true, audioTracks: 2)
        XCTAssertEqual(pipeline.snapshot.savedSeconds, 3, accuracy: 0.01)
    }
}
