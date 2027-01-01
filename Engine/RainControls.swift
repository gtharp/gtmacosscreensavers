import Foundation
import QuartzCore

public enum RainMode: String, CaseIterable, Sendable {
    /// Only rain.
    case plain
    /// The time and date pulse from one display to the next, now and then with something else.
    case time
}

/// What surfaces alongside the time.
public enum Companion: String, CaseIterable, Sendable {
    case none, city, machine
}

/// One appearance of the time: fades in, holds, dissolves back into plain rain.
struct Appearance: Equatable {
    /// Counts up by one, so the time can step from one display to the next.
    var number: Int
    var companion: Companion
    /// In seconds since the session began.
    var start: Double

    private static let fade = 3.0, rest = 2.5, first = 8.0
    private static func hold(_ companion: Companion) -> Double { companion == .none ? 3.5 : 8 }
    private static func length(_ companion: Companion) -> Double { fade + hold(companion) + fade }

    var end: Double { start + Self.length(companion) }

    func amount(at time: Double) -> Float {
        func ease(_ x: Double) -> Double { let t = min(max(x, 0), 1); return t * t * (3 - 2 * t) }
        return Float(ease((time - start) / Self.fade) * ease((end - time) / Self.fade))
    }

    /// The pattern repeats after this many: the time every 12 seconds, the city
    /// about every 3 minutes and the machine about every 7.
    private static let pattern: [Companion] = (1...105).map { $0 % 35 == 0 ? .machine : $0 % 15 == 0 ? .city : .none }
    /// When each one starts, then the length of the whole pattern.
    private static let starts: [Double] = pattern.reduce(into: [0]) { $0.append($0.last! + length($1) + rest) }

    /// Worked out from the clock alone, so every display agrees.
    static func scheduled(at time: Double) -> Appearance? {
        guard time >= first else { return nil }
        let whole = starts.last!, rounds = ((time - first) / whole).rounded(.down)
        let t = time - first - rounds * whole
        let i = (starts.firstIndex { $0 > t } ?? pattern.count) - 1
        return Appearance(number: Int(rounds) * pattern.count + i, companion: pattern[i], start: first + rounds * whole + starts[i])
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

    /// The app writes this and the sandboxed screensaver reads it.
    private let store = UserDefaults(suiteName: Bundle.main.object(forInfoDictionaryKey: "SaversGroup") as? String)

    private init() { load() }

    /// Read at the start of every session.
    func load() {
        mode = store?.string(forKey: "rain.mode").flatMap(RainMode.init) ?? .plain
        strength = (store?.object(forKey: "rain.strength") as? NSNumber)?.floatValue ?? 0.55
    }

    public func save() {
        store?.set(mode.rawValue, forKey: "rain.mode")
        store?.set(strength, forKey: "rain.strength")
    }

    /// Asked for by hand, as host time. Replaces the schedule until it is over.
    private var request: (companion: Companion, at: CFTimeInterval, number: Int)?

    public func showNow(_ companion: Companion, at time: CFTimeInterval = CACurrentMediaTime()) {
        request = (companion, time, (request?.number ?? 9999) + 1)
    }

    func appearance(at time: Double, session: SaverSession) -> Appearance? {
        if let request {
            let a = Appearance(number: request.number, companion: request.companion, start: request.at - session.start)
            if time < a.end { return a }
            self.request = nil
        }
        return mode == .time ? .scheduled(at: time) : nil
    }
}
