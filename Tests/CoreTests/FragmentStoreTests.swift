import XCTest

final class FragmentStoreTests: XCTestCase {
    func testAppendPreservesTracksAndDoesNotRewritePrefix() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let a = root.appendingPathComponent("a.mp4")
        try MediaMuxer.execute(["-y","-hide_banner","-loglevel","error","-f","lavfi","-i","testsrc=size=64x64:rate=30","-f","lavfi","-i","sine=frequency=440:sample_rate=48000","-t","1","-c:v","libx264","-pix_fmt","yuv420p","-c:a","aac","-movflags","empty_moov+default_base_moof",a.path])
        let final = root.appendingPathComponent("final.mp4")
        let store = try FragmentStore(url:final)
        let first = try store.append(a,at:0)
        let prefix = try Data(contentsOf:final)
        _ = try store.append(a,at:1)
        XCTAssertEqual(prefix,try Data(contentsOf:final).prefix(Int(first)))
        let committed = try Data(contentsOf:final)
        let bad = root.appendingPathComponent("bad.mp4")
        try Data([0,0,0,1,109,111,111,102]).write(to:bad)
        XCTAssertThrowsError(try store.append(bad,at:2))
        XCTAssertEqual(try Data(contentsOf:final),committed)
        XCTAssertEqual(MediaMuxer.probeDuration(final)!,2,accuracy:0.1)
        try MediaMuxer.execute(["-v","error","-xerror","-i",final.path,"-f","null","-"])
    }
    func testInvalidInputCannotDamageSavedMovie() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let invalid = root.appendingPathComponent("invalid.mp4")
        try Data([0,0,0,50]).write(to:invalid)
        let final = root.appendingPathComponent("final.mp4")
        let store = try FragmentStore(url:final)
        XCTAssertThrowsError(try store.append(invalid,at:0))
        XCTAssertEqual(try Data(contentsOf:final).count,0)
    }
    func testManyAacFragmentsValidateAgainstTimelineAndRejectTruncation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let segment = root.appendingPathComponent("segment.mp4")
        try MediaMuxer.execute(["-y", "-v", "error", "-f", "lavfi", "-i", "testsrc=size=64x64:rate=30",
                               "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000", "-t", "1",
                               "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac",
                               "-movflags", "empty_moov+default_base_moof", segment.path])
        let final = root.appendingPathComponent("long.mp4")
        let store = try FragmentStore(url: final)
        for second in 0..<40 { _ = try store.append(segment, at: Double(second)) }
        // Each independent AAC encode has padding; the fragment timestamp end,
        // not the sum of encoded durations, is the recording's actual length.
        XCTAssertNoThrow(try DurablePipeline.validate(final, duration: 40, video: true, audioTracks: 1))
        XCTAssertThrowsError(try DurablePipeline.validate(final, duration: 41, video: true, audioTracks: 1))
        XCTAssertThrowsError(try DurablePipeline.validate(final, duration: 40, video: true, audioTracks: 3))
    }
}
