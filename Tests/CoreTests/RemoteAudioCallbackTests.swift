import XCTest

/// Exercises the real worker/downmix/callback path. A mapping-only test cannot
/// detect a Swift exclusivity violation inside withUnsafeMutableBufferPointer.
final class RemoteAudioCallbackTests: XCTestCase {
    private final class Source: BlockAudioSource {
        var blocks: [CapturedBlock]
        init(channels: Int) {
            blocks = []
            for n in 0..<12 {
                var samples: [Float] = []
                for i in 0..<(4 * channels) { samples.append(Float(n * 100 + i)) }
                let block = CapturedBlock(frames: 4, channels: channels, samples: samples,
                                          hostTime: 1, sampleTime: Double(n * 4), timestampFlags: 0,
                                          sequence: UInt64(n), droppedBefore: 0)
                blocks.append(block)
            }
        }
        func readBlock(into buffer: inout [Float]) throws -> CapturedBlock? {
            blocks.isEmpty ? nil : blocks.removeFirst()
        }
    }
    private func exercise(channels: Int, labels: [String], left: Int, right: Int) throws {
        let done = expectation(description: "all remote audio blocks delivered")
        done.expectedFulfillmentCount = 12
        let source = Source(channels: channels)
        let descriptor = TapDescriptor(deviceUID: "test", tapUID: "test", aggregateUID: "test",
                                       clockDeviceUID: "test", sampleRate: 48_000,
                                       channels: UInt32(channels), bytesPerFrame: UInt32(channels*4), formatFlags: 0)
        let recorder = try RemoteAudioRecorder(source: source, descriptor: descriptor,
                                               labels: labels, mode: .stereoDownmix,
                                               wavURL: nil, monitorRing: nil)
        var received: [[Float]] = []
        recorder.onSamples = { samples, rate in
            XCTAssertEqual(rate, 48_000)
            received.append(samples)
            done.fulfill()
        }
        recorder.start()
        wait(for: [done], timeout: 3)
        let stats = recorder.stop() // drains the worker before reading received
        XCTAssertEqual(stats.frames, 48)
        XCTAssertEqual(received.count, 12)
        for (n, samples) in received.enumerated() {
            var expected: [Float] = []
            for f in 0..<4 {
                let base = n * 100 + f * channels
                expected.append(Float(base + left))
                expected.append(Float(base + right))
            }
            XCTAssertEqual(samples, expected, "callbacks must own independent samples")
        }
    }
    func testStereoStreamingCallbackDoesNotCrashOrAlias() throws {
        try exercise(channels: 2, labels: ["FL","FR"], left: 0, right: 1)
    }
    func testMonoStreamingCallbackDuplicatesBothChannels() throws {
        try exercise(channels: 1, labels: ["M"], left: 0, right: 0)
    }
    func testMultichannelStreamingCallbackUsesLabels() throws {
        try exercise(channels: 8, labels: ["FC","LFE","FL","FR","BL","BR","SL","SR"], left: 2, right: 3)
    }
}
