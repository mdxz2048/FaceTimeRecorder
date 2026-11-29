import XCTest
import AVFoundation

final class FragmentTimingTests: XCTestCase {
    func testProductionFragmentsHaveNoOverlappingAudioOrAccumulatedDuration() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let video = root.appendingPathComponent("video.mp4")
        let remote = root.appendingPathComponent("remote.wav")
        let mic = root.appendingPathComponent("mic.wav")
        try MediaMuxer.execute(["-y","-v","error","-f","lavfi","-i","testsrc=size=64x64:rate=30","-t","1",
                               "-c:v","libx264","-bf","0","-pix_fmt","yuv420p",video.path])
        for (url, hz) in [(remote,440),(mic,660)] {
            try MediaMuxer.execute(["-y","-v","error","-f","lavfi","-i","sine=frequency=\(hz):sample_rate=48000",
                                   "-t","1","-ac","2","-c:a","pcm_f32le",url.path])
        }
        let part = root.appendingPathComponent("part.mp4")
        try MediaMuxer.execute(MediaMuxer.fragmentArguments(video: video, remoteWAV: remote,
                                                          micWAV: mic, output: part, duration: 1))
        let final = root.appendingPathComponent("final.mp4")
        let store = try FragmentStore(url: final)
        for n in 0..<40 { _ = try store.append(part, at: Double(n)) }
        try DurablePipeline.validate(final, duration: 40, video: true, audioTracks: 3)
        let asset = AVURLAsset(url: final)
        XCTAssertEqual(asset.duration.seconds, 40, accuracy: 0.01, "Apple players must not sum encoder padding")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: MediaMuxer.locateFFmpeg()!).deletingLastPathComponent().appendingPathComponent("ffprobe")
        process.arguments = ["-v","error","-show_packets","-show_entries","packet=stream_index,dts_time,duration_time","-of","json",final.path]
        let pipe = Pipe(); process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
        try process.run(); let data = pipe.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let packets = json["packets"] as! [[String: Any]]
        var ends: [Int: Double] = [:]
        for p in packets {
            let id = p["stream_index"] as! Int
            let dts = Double(p["dts_time"] as! String)!
            let duration = Double(p["duration_time"] as! String)!
            if let end = ends[id] { XCTAssertGreaterThanOrEqual(dts + 0.000002, end, "track \(id) overlaps at a segment boundary") }
            ends[id] = dts + duration
        }
        XCTAssertEqual(ends.count, 4)
        for end in ends.values { XCTAssertEqual(end, 40, accuracy: 0.0001) }
    }
}
