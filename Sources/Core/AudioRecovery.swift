import Dispatch

/// Called once per second on the watchdog queue. A missing source is retried
/// indefinitely with bounded backoff. Pause time never counts as a stall.
struct AudioRecovery {
    private var previous: UInt64 = 0
    private var stalled = 0
    private var delay = 0
    private var backoff = 1

    mutating func tick(enabled: Bool, active: Bool, frames: UInt64?) -> Bool {
        guard enabled, active else {
            self = AudioRecovery()
            return false
        }
        if let frames {
            if frames > previous {
                self = AudioRecovery()
                previous = frames
                return false
            }
            stalled += 1
            guard stalled >= 5 else { return false }
        } else if delay > 0 {
            delay -= 1
            return false
        }
        previous = 0
        stalled = 0
        delay = backoff - 1
        backoff = min(5, backoff * 2)
        return true
    }
}

/// Lifecycles are serialized by RecorderEngine. The stop barrier must run
/// outside the engine lock because an in-flight rebuild also takes that lock.
final class RecoveryWatchdog {
    private let queue = DispatchQueue(label: "com.mdxz.facetime.recorder.audio-watch")
    private var timer: DispatchSourceTimer?

    func start(interval: DispatchTimeInterval = .seconds(1), handler: @escaping () -> Void) {
        precondition(timer == nil)
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + interval, repeating: interval)
        source.setEventHandler(handler: handler)
        timer = source
        source.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
        queue.sync {}
    }
}
