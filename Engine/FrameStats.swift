import Foundation
import os

/// Collects timings from Metal's callback threads and logs them every 5 s.
nonisolated final class FrameStats: Sendable {
    private struct State {
        var began = 0.0
        var callbacks: [Double] = []
        var presented: [Double] = []
        var neverShown = 0
        var early = 0
        var tardy = 0
        var lastShown = 0.0
        var gpu: [Double] = []
        var skipped = 0
        var errors = 0
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let label: String

    init(label: String) { self.label = label }

    func gpu(_ seconds: Double, failed: Bool) {
        state.withLock { $0.gpu.append(seconds); if failed { $0.errors += 1 } }
    }
    /// Seconds since macOS last confirmed a frame reached the screen.
    func unconfirmed(at now: Double) -> Double {
        state.withLock { $0.lastShown == 0 ? 0 : now - $0.lastShown }
    }
    func skipped() { state.withLock { $0.skipped += 1 } }

    /// `time` is 0 when macOS never showed the frame. Early and late are judged
    /// against the moment the display link promised.
    func presented(at time: Double, target: Double) {
        state.withLock {
            guard time > 0 else { $0.neverShown += 1; return }
            $0.presented.append(time)
            $0.lastShown = time
            if time < target - 0.004 { $0.early += 1 }
            if time > target + 0.004 { $0.tardy += 1 }
        }
    }

    func callback(at time: Double) {
        let done: State? = state.withLock { s in
            if s.began == 0 { s.began = time }
            s.callbacks.append(time)
            guard time - s.began >= 5 else { return nil }
            let old = s
            s = State()
            s.began = time
            s.callbacks = [time]
            s.presented = old.presented.suffix(1)
            s.lastShown = old.lastShown
            return old
        }
        guard let done, done.presented.count > 1 else {
            if let done { Log.perf.notice("\(self.label, privacy: .public): \(done.callbacks.count, privacy: .public) callbacks but nothing shown, \(done.neverShown, privacy: .public) reported as dropped, \(done.gpu.count, privacy: .public) drawn") }
            return
        }
        let calls = zip(done.callbacks.dropFirst(), done.callbacks).map { $0 - $1 }
        let gaps = zip(done.presented.dropFirst(), done.presented).map { $0 - $1 }
        let span = done.presented.last! - done.presented[0]
        let fps = Double(gaps.count) / span
        let gpu = done.gpu.reduce(0, +) / Double(max(done.gpu.count, 1)) * 1000
        let uneven = gaps.filter { $0 < 0.0125 || $0 > 0.0208 }.count
        Log.perf.notice("""
        \(self.label, privacy: .public): \(fps, format: .fixed(precision: 2), privacy: .public) fps, \
        worst gap \((gaps.max() ?? 0) * 1000, format: .fixed(precision: 1), privacy: .public) ms, \
        uneven \(uneven, privacy: .public), early \(done.early, privacy: .public), late \(done.tardy, privacy: .public), worst callback gap \((calls.max() ?? 0) * 1000, format: .fixed(precision: 1), privacy: .public) ms, \
        never shown \(done.neverShown, privacy: .public), skipped \(done.skipped, privacy: .public), errors \(done.errors, privacy: .public), \
        gpu \(gpu, format: .fixed(precision: 2), privacy: .public) ms avg \
        \((done.gpu.max() ?? 0) * 1000, format: .fixed(precision: 2), privacy: .public) max, \
        \(Log.footprintMB, format: .fixed(precision: 0), privacy: .public) MB
        """)
    }
}
