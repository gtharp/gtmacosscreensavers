import QuartzCore

public enum RainMode: String, CaseIterable, Sendable {
    /// Only rain.
    case plain
    /// The time and date surface every minute or so, sometimes with something else.
    case time
}

/// What surfaces alongside the time.
public enum Companion: String, CaseIterable, Sendable {
    case none, city, machine
}

/// One appearance of the time: fades in, holds, dissolves back into plain rain.
struct Appearance: Equatable {
    var number: Int
    var companion: Companion
    /// In seconds since the session began.
    var start: Double

    private static let fadeIn = 2.8, fadeOut = 2.8
    private static let every = 60.0, first = 12.0

    func amount(at time: Double) -> Float {
        func ease(_ x: Double) -> Double { let t = min(max(x, 0), 1); return t * t * (3 - 2 * t) }
        let t = time - start, hold = companion == .none ? 5.0 : 8.0
        return Float(ease(t / Self.fadeIn) * (1 - ease((t - Self.fadeIn - hold) / Self.fadeOut)))
    }

    /// Worked out from the clock and seed alone, so every display agrees.
    static func scheduled(at time: Double, seed: UInt32) -> Appearance? {
        let n = Int((time - first) / every)
        guard time >= first else { return nil }
        // Never quite on the minute.
        let wander = Double(scramble(seed, n) % 1000) / 1000 * 24
        // Every third brings the city, every seventh the machine.
        let companion: Companion = (n + 1) % 7 == 0 ? .machine : (n + 1) % 3 == 0 ? .city : .none
        return Appearance(number: n, companion: companion, start: first + Double(n) * every + (n == 0 ? 0 : wander))
    }

    static func scramble(_ seed: UInt32, _ n: Int) -> UInt32 {
        var g = SplitMix(state: UInt64(seed) << 32 | UInt64(UInt32(truncatingIfNeeded: n)))
        return UInt32(truncatingIfNeeded: g.next())
    }
}

/// What can change while the rain runs.
public final class RainControls {
    public static let shared = RainControls()
    public var mode = RainMode.plain
    /// 0 is plain rain, 1 is unmistakable.
    public var strength: Float = 0.55

    /// Asked for by hand, as host time. Replaces the schedule until it is over.
    private var request: (companion: Companion, at: CFTimeInterval, number: Int)?

    public func showNow(_ companion: Companion, at time: CFTimeInterval = CACurrentMediaTime()) {
        request = (companion, time, (request?.number ?? 9999) + 1)
    }

    func appearance(at time: Double, session: SaverSession) -> Appearance? {
        if let request {
            let a = Appearance(number: request.number, companion: request.companion, start: request.at - session.start)
            if time < a.start + 20 { return a }
            self.request = nil
        }
        return mode == .time ? .scheduled(at: time, seed: session.seed) : nil
    }
}
