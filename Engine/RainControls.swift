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

/// One appearance of the time: rains in, holds, then drips away with the rain.
struct Appearance: Equatable {
    /// Counts up by one, so the time can step from one display to the next.
    var number: Int
    var companion: Companion
    /// In seconds since the session began.
    var start: Double

    /// The rain fills it in over `fill` and carries it off over `drip`. See Rain.metal.
    private static let fill = 5.5, drip = 5.0, rest = 0.5, first = 8.0
    private static func hold(_ companion: Companion) -> Double { companion == .none ? 3 : 8 }
    private static func length(_ companion: Companion) -> Double { fill + hold(companion) + drip }

    var end: Double { start + Self.length(companion) }

    private static func ease(_ x: Double) -> Float { let t = Float(min(max(x, 0), 1)); return t * t * (3 - 2 * t) }

    func isShowing(at time: Double) -> Bool { time > start && time < end }

    /// Seconds since its characters began to let go. Below 0 until then.
    func drip(at time: Double) -> Double { time - (end - Self.drip) }

    /// How much the characters still bend over it.
    func bend(at time: Double) -> Float {
        isShowing(at: time) ? Self.ease((time - start) / Self.fill) * (1 - Self.ease(drip(at: time) / 2)) : 0
    }

    /// The pattern repeats after this many: the time every 14 seconds, the city
    /// about every 3 minutes and the machine about every 7.
    private static let pattern: [Companion] = (1...390).map { $0 % 30 == 0 ? .machine : $0 % 13 == 0 ? .city : .none }
    /// When each one starts, then the length of the whole pattern.
    private static let starts: [Double] = pattern.reduce(into: [0]) { $0.append($0.last! + length($1) + rest) }

    /// Worked out from the clock alone, so every display agrees.
    static func scheduled(at time: Double) -> Appearance? {
        guard time >= first else { return nil }
        let whole = starts.last!, rounds = ((time - first) / whole).rounded(.down)
        let t = max(0, time - first - rounds * whole)
        let i = max(0, (starts.firstIndex { $0 > t } ?? pattern.count) - 1)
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

    private var savedMode = RainMode.plain

    private init() { load() }

    /// Read at the start of every session.
    func load() {
        mode = sharedSettings?.string(forKey: "rain.mode").flatMap(RainMode.init) ?? .plain
        savedMode = mode
        strength = (sharedSettings?.object(forKey: "rain.strength") as? NSNumber)?.floatValue ?? 0.55
    }

    public func save() {
        sharedSettings?.set(mode.rawValue, forKey: "rain.mode")
        sharedSettings?.set(strength, forKey: "rain.strength")
        if mode != savedMode {
            savedMode = mode
            NotificationCenter.default.post(name: .rainModeChanged, object: nil)
        }
    }

    /// Asked for by hand, as host time. Replaces the schedule until it is over.
    private var request: (companion: Companion, at: CFTimeInterval, number: Int)?
    var hasRequest: Bool { request != nil }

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

extension Notification.Name { static let rainModeChanged = Notification.Name("rainModeChanged") }
