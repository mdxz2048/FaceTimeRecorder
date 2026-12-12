import AVFoundation
import Foundation
import Darwin

enum CallAudioState: Sendable {
    case disabled, waiting, receiving, recovering
}

public struct SaveStatus: Sendable {
    var savedSeconds = 0.0
    var recordedSeconds = 0.0
    var warning: String?
    var stopReason: String?
    var callAudio: CallAudioState = .disabled
    var capturingDisplay = false
    var audioWarning: String?
    var reviewMessage: String?
}

/// Separate capture and save queues. No capture restart at segment boundaries.
final class DurablePipeline: @unchecked Sendable {
    private let capture = DispatchQueue(label: "recorder.segment")
    private let save = DispatchQueue(label: "recorder.save")
    private let lock = NSLock()
    private var status = SaveStatus()
    private let space: (URL) throws -> Int64
    private var captureError: String?
    private let store: FragmentStore
    private let root: URL
    private let videoEnabled: Bool
    private let remoteEnabled: Bool
    private let micEnabled: Bool
    private var segments: [Int: Segment] = [:]
    private var timer: DispatchSourceTimer?
    private let now: () -> Double
    private let epoch: Double
    private var pausedAt: Double?
    private var pauseTotal = 0.0
    private var stopping = false
    private var nextIndex = 0
    private var remoteEnd: Int?
    private var micEnd: Int?
    private var remoteConnectionError = false
    private var remoteHealth = TrackHealth()
    private var micHealth = TrackHealth()
    private var acceptedEnd = 0.0
    private var width = 0, height = 0
    private var lastVideoSample: CMSampleBuffer?
    private var videoStartedAt: Double?
    private let slots = DispatchSemaphore(value: 12)
    private let reserved: URL
    private static let reserveBytes = 64 * 1024 * 1024

    init(root: URL, output: URL, video: Bool, remote: Bool, mic: Bool, clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }, space: @escaping (URL) throws -> Int64 = DurablePipeline.freeBytes) throws {
        now = clock; epoch = clock(); self.space = space
        status.callAudio = remote ? .waiting : .disabled
        self.root = root; videoEnabled = video; remoteEnabled = remote; micEnabled = mic
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        reserved = root.appendingPathComponent("finish.reserve")
        let free = try space(root)
        guard free > 512 * 1024 * 1024 else { throw FragmentStore.Failure.message("空间不足：至少需要 512 MB 才能开始录制") }
        // Reserve actual blocks, not a sparse file.
        let reserveURL = reserved
        var initialized = false
        let fd = open(reserveURL.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard fd >= 0 else {
            throw FragmentStore.Failure.message("无法预留收尾空间")
        }
        defer { if !initialized { try? FileManager.default.removeItem(at: reserveURL) } }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        for _ in 0..<64 { try h.write(contentsOf: Data(repeating: 0, count: 1024*1024)) }
        try h.synchronize(); try h.close()
        store = try FragmentStore(url: output)
        initialized = true
        let timer = DispatchSource.makeTimerSource(queue: capture)
        timer.schedule(deadline: .now()+1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.maintain() }
        self.timer = timer; timer.resume()
    }
    static func freeBytes(_ url: URL) throws -> Int64 {
        let values = try FileManager.default.attributesOfFileSystem(forPath: url.path)
        guard let n = values[.systemFreeSize] as? NSNumber else { throw FragmentStore.Failure.message("无法读取剩余空间") }
        return n.int64Value
    }
    var snapshot: SaveStatus { lock.lock(); defer { lock.unlock() }; return status }
    private func fail(_ text: String) { lock.lock(); if status.stopReason == nil { status.stopReason = text }; lock.unlock() }
    private func time() -> Double { max(0, (pausedAt ?? now())-epoch-pauseTotal) }
    func setPaused(_ flag: Bool) { capture.sync { if flag { if pausedAt == nil { pausedAt = now() } } else if let p = pausedAt { pauseTotal += now()-p; pausedAt = nil } } }
    private func submit(_ action: @escaping () throws -> Void) {
        // Apply bounded backpressure, never silently discard accepted media.
        slots.wait()
        capture.async { [self] in
            defer { slots.signal() }
            guard !stopping else { return }
            do { try action() } catch { captureError = String(describing:error); fail("写入失败，已保留素材：\(error)") }
        }
    }
    func video(_ sample: CMSampleBuffer) {
        let arrived = now()
        submit { [self] in
            guard pausedAt == nil else { return }
            let t = max(0, time()-(now()-arrived))
            if let image = CMSampleBufferGetImageBuffer(sample) { width = CVPixelBufferGetWidth(image); height = CVPixelBufferGetHeight(image) }
            lastVideoSample = sample
            let s = try segment(Int(t/60))
            try s.video(sample, time: t-Double(s.index)*60, width: width, height: height)
            acceptedEnd = max(acceptedEnd,t+1.0/30)
        }
    }
    func audio(_ values: [Float], rate: Double, remote: Bool) {
        let arrived = now()
        submit { [self] in
            guard pausedAt == nil, rate > 0 else { return }
            guard remote ? remoteEnabled : micEnabled else { return }
            let count = values.count/2
            guard count > 0 else { return }
            let duration = Double(count)/rate
            let end = max(0,time()-(now()-arrived)), begin = max(0,end-duration)
            if remote { remoteHealth.observe(values, begin: begin, end: end) }
            else { micHealth.observe(values, begin: begin, end: end) }
            // Use sample counts within a continuous run; only pad real gaps.
            let observed = Int(begin*48_000)
            var start = (remote ? remoteEnd : micEnd) ?? observed
            if observed-start > 12_000 { start = observed }
            let frames = max(1,Int(duration*48_000))
            var samples = [Float](repeating: 0,count: frames*2)
            for f in 0..<frames { let p = Double(f)*rate/48_000; let a = min(Int(p),count-1); let b = min(a+1,count-1); let x = Float(p-Double(a)); for c in 0..<2 { samples[f*2+c] = values[a*2+c]*(1-x)+values[b*2+c]*x } }
            var consumed = 0
            while consumed < frames {
                let absolute = start+consumed
                let s = try segment(absolute/(60*48_000))
                let position = absolute%(60*48_000)
                let n = min(frames-consumed,60*48_000-position)
                try s.audio(Array(samples[(consumed*2)..<(consumed+n)*2]), frame: position, remote: remote)
                consumed += n
            }
            if remote { remoteEnd = start+frames } else { micEnd = start+frames }
            acceptedEnd = max(acceptedEnd,Double(start+frames)/48_000)
        }
    }
    private func segment(_ index: Int) throws -> Segment {
        if let s = segments[index] { return s }
        guard index >= nextIndex else { throw FragmentStore.Failure.message("收到已封闭片段的迟到数据") }
        let s = try Segment(index: index, root: root, remote: remoteEnabled, mic: micEnabled)
        if videoEnabled, let lastVideoSample, width > 0, height > 0 {
            try s.video(lastVideoSample, time: 0, width: width, height: height)
        }
        segments[index] = s
        return s
    }
    func setRemoteConnectionError(_ failed: Bool) {
        capture.async { [weak self] in self?.remoteConnectionError = failed }
    }

    func setCapturingDisplay(_ flag: Bool) {
        lock.lock(); status.capturingDisplay = flag; lock.unlock()
    }

    func videoStarted() { capture.sync { videoStartedAt = time() } }
    func poll() { capture.sync { maintain() } }
    private func maintain() {
        guard !stopping else { return }
        do {
            let free = try space(root)
            // 20 Mb/s video + two float PCM tracks + temporary encoded segment.
            // Leave enough for the active minute AND the pending save queue.
            if free < 512*1024*1024 { fail("存储空间不足，已停止采集并保存剩余内容") }
            let elapsed = time()
            if videoEnabled, lastVideoSample == nil, let videoStartedAt, elapsed - videoStartedAt >= 10 {
                videoInterrupted("开始后 10 秒仍未收到首帧，请检查录屏权限和窗口状态")
            }
            let call: CallAudioState = remoteEnabled ? remoteHealth.callState(at: elapsed) : .disabled
            var warnings: [String] = []
            if call == .recovering || (remoteEnabled && remoteConnectionError) { warnings.append("对方声音") }
            if micEnabled && elapsed - (micHealth.lastDelivery ?? 0) >= 5 { warnings.append("麦克风") }
            lock.lock()
            status.callAudio = call
            status.warning = free >= 512*1024*1024 && free < 2*1024*1024*1024 ? "存储空间不足 2 GB" : nil
            status.audioWarning = warnings.isEmpty ? nil : warnings.joined(separator: "、") + "未收到音频数据，正在尝试恢复。录制仍在继续。"
            status.recordedSeconds = acceptedEnd
            lock.unlock()
            while Double(nextIndex+1)*60+2 < time() {
                let s = try segment(nextIndex); nextIndex += 1
                try seal(s,duration: 60)
            }
        } catch { fail("保存失败：\(error)") }
    }
    private func seal(_ s: Segment, duration: Double) throws {
        try s.close(duration: duration)
        if let captureError { throw FragmentStore.Failure.message(captureError) }
        segments.removeValue(forKey: s.index)
        save.async { [self] in
            do {
                // A failed earlier segment blocks successors; never create a hole.
                if FileManager.default.fileExists(atPath: root.appendingPathComponent("failed").path) { return }
                try process(s,duration: duration)
            } catch { try? Data(String(describing:error).utf8).write(to: root.appendingPathComponent("failed")); fail("保存失败，原始素材已保留：\(error)") }
        }
    }
    private func process(_ s: Segment, duration: Double) throws {
        let video = FileManager.default.fileExists(atPath:s.movie.path) ? s.movie : nil
        guard !videoEnabled || video != nil else { throw FragmentStore.Failure.message("视频采集缺失，未删除素材") }
        let out = s.directory.appendingPathComponent("ready.mp4")
        let args = MediaMuxer.fragmentArguments(video: video,
                                               remoteWAV: remoteEnabled ? s.remoteURL : nil,
                                               micWAV: micEnabled ? s.micURL : nil,
                                               output: out, duration: duration)
        try MediaMuxer.execute(args)
        try MediaMuxer.execute(["-hide_banner", "-loglevel", "error", "-xerror", "-i", out.path,
                                "-map", "0", "-fps_mode", "passthrough", "-enc_time_base:v", "demux", "-f", "null", "-"])
        try Self.validate(out,duration: duration,video:videoEnabled,audioTracks:1+(remoteEnabled ? 1 : 0)+(micEnabled ? 1 : 0))
        let offset = try store.append(out,at:Double(s.index)*60)
        // Atomic durable commit happens before deleting ANY of this segment.
        let checkpoint: [String:Any] = ["bytes":offset,"savedSeconds":Double(s.index)*60+duration]
        let ck = root.appendingPathComponent("checkpoint.json")
        try JSONSerialization.data(withJSONObject:checkpoint).write(to:ck,options:.atomic)
        let h = try FileHandle(forWritingTo:ck); try h.synchronize(); try h.close()
        let directory = open(root.path,O_RDONLY)
        guard directory >= 0 else { throw FragmentStore.Failure.message("无法同步保存记录") }
        defer { Darwin.close(directory) }
        guard fsync(directory) == 0 else { throw FragmentStore.Failure.message("保存记录未落盘") }
        lock.lock(); status.savedSeconds = Double(s.index)*60+duration; lock.unlock()
        try FileManager.default.removeItem(at:s.directory)
    }
    static func validate(_ url: URL,duration: Double,video: Bool,audioTracks: Int) throws {
        let probe = try MediaMuxer.probeTimeline(url)
        let videos = probe.streams.filter { $0.codec_type == "video" }
        let audio = probe.streams.filter { $0.codec_type == "audio" }
        guard duration.isFinite, duration > 0,
              let actual = Double(probe.format.duration ?? ""), actual.isFinite,
              audio.count == audioTracks, videos.count == (video ? 1 : 0) else {
            throw FragmentStore.Failure.message("成片轨道不完整，文件及未提交素材已保留")
        }
        let streams = audio + videos
        guard abs(actual - duration) < 0.25,
              streams.allSatisfy({ stream in
                  guard let end = stream.end else { return false }
                  return abs(end - duration) < 0.25
              }) else {
            throw FragmentStore.Failure.message(String(format: "成片时间轴校验失败：预计 %.3f 秒，读取 %.3f 秒；文件已保留", duration, actual))
        }
    }
    func videoInterrupted(_ reason: String) {
        guard videoEnabled else { return }
        let message = "画面采集中断，录制已提前结束：" + reason
        lock.lock()
        if status.reviewMessage == nil { status.reviewMessage = message }
        if status.stopReason == nil { status.stopReason = message }
        lock.unlock()
    }

    func abortStartup() {
        timer?.cancel()
        timer = nil
        capture.sync {
            stopping = true
            try? FileManager.default.removeItem(at: reserved)
            for segment in segments.values {
                try? segment.close(duration: min(60, max(0.001, acceptedEnd - Double(segment.index)*60)))
            }
            segments.removeAll()
        }
        save.sync { store.discardIfEmpty() }
    }

    func drainCapture() { capture.sync {} }
    func finish() throws {
        timer?.cancel(); timer = nil
        // Even if closing a tail segment fails, wait for earlier saves before
        // returning control or allowing the app to terminate.
        defer { save.sync { store.discardIfEmpty() } }
        // Stop producers first, then drain all accepted work and flush the tail.
        try capture.sync {
            stopping = true
            try? FileManager.default.removeItem(at:reserved)
            let elapsed = max(acceptedEnd, time())
            var notes: [String] = []
            if remoteEnabled, let note = remoteHealth.review("对方声音", at: elapsed) { notes.append(note) }
            if micEnabled, let note = micHealth.review("麦克风", at: elapsed) { notes.append(note) }
            lock.lock()
            if let message = status.reviewMessage { notes.insert(message, at: 0) }
            status.reviewMessage = notes.isEmpty ? nil : notes.joined(separator: "\n")
            lock.unlock()
            for i in segments.keys.sorted() { if let s = segments[i] { try seal(s,duration:min(60,max(0.001,acceptedEnd-Double(i)*60))) } }
        }
        save.sync {}
        let s = snapshot
        guard !FileManager.default.fileExists(atPath:root.appendingPathComponent("failed").path),s.savedSeconds >= acceptedEnd-0.25 else { throw FragmentStore.Failure.message(s.stopReason ?? "保存未完成，素材已保留") }
        try Self.validate(store.url,duration:acceptedEnd,video:videoEnabled,audioTracks:1+(remoteEnabled ? 1 : 0)+(micEnabled ? 1 : 0))
    }
}

/// Observe source PCM before padding. Padded silence must not count as capture.
private struct TrackHealth {
    var lastSignal: Double?
    var lastDelivery: Double?
    var hadGap = false

    mutating func observe(_ samples: [Float], begin: Double, end: Double) {
        if lastSignal != nil, let previous = lastDelivery, begin - previous >= 5 { hadGap = true }
        lastDelivery = end
        if samples.contains(where: { $0.isFinite && abs($0) > 0.00001 }) { lastSignal = end }
    }

    // A process or a stream of silent buffers does not establish a call.
    // Once a signal has arrived, mute is normal as long as buffers keep coming.
    func callState(at time: Double) -> CallAudioState {
        guard lastSignal != nil, let lastDelivery else { return .waiting }
        return time - lastDelivery >= 5 ? .recovering : .receiving
    }

    func review(_ name: String, at time: Double) -> String? {
        guard let lastDelivery else { return name + "未收到音频数据。" }
        guard lastSignal != nil else { return name + "全程未检测到声音。" }
        return hadGap || time - lastDelivery >= 5 ? name + "采集中断过，部分声音可能缺失。" : nil
    }
}

private final class Segment {
    let index: Int
    let directory: URL
    let movie: URL
    let remoteURL: URL
    let micURL: URL
    private var remote: WAVWriter?
    private var mic: WAVWriter?
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var lastFrame: CMSampleBuffer?
    private var lastFrameTime = -1.0
    init(index: Int,root: URL,remote: Bool,mic: Bool) throws {
        self.index = index; directory = root.appendingPathComponent(String(format:"part-%05d",index))
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        movie = directory.appendingPathComponent("screen.mov")
        remoteURL = directory.appendingPathComponent("remote.wav"); micURL = directory.appendingPathComponent("microphone.wav")
        if remote { self.remote = try WAVWriter(url:remoteURL,sampleRate:48_000,channels:2) }
        if mic { self.mic = try WAVWriter(url:micURL,sampleRate:48_000,channels:2) }
    }
    func audio(_ samples: [Float],frame: Int,remote: Bool) throws {
        guard let w = remote ? self.remote : mic else { return }
        try pad(w,to:frame)
        // Host timestamps jitter. Do not overwrite earlier samples.
        try w.write(samples)
    }
    private func pad(_ w: WAVWriter,to frames: Int) throws {
        let zeros = [Float](repeating:0,count:8192*2)
        while Int(w.framesWritten) < frames { try w.write(zeros,frames:min(8192,frames-Int(w.framesWritten))) }
    }
    func video(_ sample: CMSampleBuffer,time: Double,width: Int,height: Int) throws {
        if writer == nil {
            let w = try AVAssetWriter(outputURL:movie,fileType:.mov)
            w.movieFragmentInterval = CMTime(seconds:2,preferredTimescale:600)
            let i = AVAssetWriterInput(mediaType:.video,outputSettings:[AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:width,AVVideoHeightKey:height,AVVideoCompressionPropertiesKey:[AVVideoAverageBitRateKey:20_000_000, AVVideoAllowFrameReorderingKey:false]])
            i.expectsMediaDataInRealTime = true
            w.add(i); guard w.startWriting() else { throw w.error! }; w.startSession(atSourceTime:.zero)
            writer = w; input = i
        }
        // A delayed first ScreenCaptureKit callback must not shorten the track
        // or shift it ahead of audio when FFmpeg rebases the input start time.
        if lastFrame == nil, time > 0 { try appendVideo(sample, time: 0) }
        try appendVideo(sample, time: time)
    }
    private func appendVideo(_ sample: CMSampleBuffer, time: Double) throws {
        guard time > lastFrameTime + 1.0 / 60_000,
              let w = writer, let i = input else { return }
        let deadline = Date().addingTimeInterval(5)
        while !i.isReadyForMoreMediaData,w.status == .writing,Date() < deadline { usleep(1000) }
        var timing = CMSampleTimingInfo(duration:CMTime(value:1,timescale:30),presentationTimeStamp:CMTime(seconds:time,preferredTimescale:60_000),decodeTimeStamp:.invalid)
        var copy: CMSampleBuffer?
        let result = CMSampleBufferCreateCopyWithNewTiming(allocator:kCFAllocatorDefault,sampleBuffer:sample,sampleTimingEntryCount:1,sampleTimingArray:&timing,sampleBufferOut:&copy)
        guard result == noErr,let copy,i.isReadyForMoreMediaData,i.append(copy) else { throw FragmentStore.Failure.message(w.error?.localizedDescription ?? "视频写入超时") }
        lastFrame = sample
        lastFrameTime = time
    }
    func close(duration: Double) throws {
        for w in [remote,mic].compactMap({$0}) { try pad(w,to:Int(duration*48_000)); try w.close() }
        if let w = writer {
            // Static/minimized windows need not emit a frame near the boundary.
            // Hold the most recent real frame through the audio tail.
            if let lastFrame { try appendVideo(lastFrame, time: max(0, duration - 1.0 / 30)) }
            input?.markAsFinished(); w.endSession(atSourceTime:CMTime(seconds:duration,preferredTimescale:60_000))
            let done = DispatchSemaphore(value:0); w.finishWriting { done.signal() }
            guard done.wait(timeout:.now()+30) == .success,w.status == .completed else { throw FragmentStore.Failure.message(w.error?.localizedDescription ?? "分段收尾失败") }
        }
    }
}
