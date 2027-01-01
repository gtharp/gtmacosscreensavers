import AppKit

/// What every display in one run of the screensaver shares.
public final class SaverSession {
    public let number: Int
    public let seed: UInt32
    public let start: CFTimeInterval
    public internal(set) var layout: CanvasLayout { didSet { parts = [:]; world = nil } }
    /// Simulation state every display draws from, made by the first scene to need it.
    var world: AnyObject?
    private var parts: [String: SaverSession] = [:]

    init(number: Int, seed: UInt32, start: CFTimeInterval, layout: CanvasLayout) {
        (self.number, self.seed, self.start, self.layout) = (number, seed, start, layout)
    }

    /// What one display draws: its slice of the shared canvas, or a canvas of its own.
    func part(for slice: DisplaySlice) -> (session: SaverSession, slice: DisplaySlice) {
        guard layout.arrangement != .span, layout.slices.count > 1 else { return (self, slice) }
        var alone = slice
        alone.rect.origin = .zero
        // Displays of one size can share everything when they show the same picture.
        let same = layout.arrangement == .mirror
        let key = same ? "\(slice.rect.size)" : "\(slice.id)"
        if let part = parts[key] { return (part, alone) }
        let part = SaverSession(number: number, seed: same ? seed : Appearance.scramble(seed, Int(slice.id)), start: start,
                                layout: CanvasLayout(only: alone))
        parts[key] = part
        return (part, alone)
    }
}

/// Hands out the current session. The process outlives many sessions, and a new
/// one can begin before macOS drops the old one's views, so a session ends when
/// macOS says it will stop or when its last view leaves, whichever comes first.
final class SessionCenter {
    static let shared = SessionCenter()

    private var current: SaverSession?
    private var users: [ObjectIdentifier: SaverSession] = [:]
    /// Full-size views by display, newest last. Only the newest one draws.
    private var stacks: [CGDirectDisplayID: [EngineView]] = [:]
    private var count = 0
    private var observers: [any NSObjectProtocol] = []

    private init() {
        // A Settings preview may already be running when the real thing starts,
        // so `didstart` ends a session too.
        observers = ["didstart", "willstop"].map { name in
            DistributedNotificationCenter.default().addObserver(
                forName: .init("com.apple.screensaver.\(name)"), object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated { SessionCenter.shared.endCurrent(reason: name) }
            }
        }
    }

    func isCurrent(_ session: SaverSession) -> Bool { session === current }

    func join(_ user: AnyObject) -> SaverSession {
        let session: SaverSession
        if let current {
            session = current
        } else {
            count += 1
            DisplayControls.shared.load()
            session = SaverSession(number: count, seed: .random(in: 1 ... .max),
                                   start: CACurrentMediaTime(), layout: .current())
            current = session
            RainControls.shared.load()
            Log.life.notice("session \(session.number, privacy: .public) begins, seed \(String(session.seed, radix: 16), privacy: .public), \(session.layout.slices.count, privacy: .public) displays")
        }
        users[ObjectIdentifier(user)] = session
        return session
    }

    /// Called when a view starts filling a display.
    func filled(_ display: CGDirectDisplayID, by view: EngineView) {
        for id in stacks.keys { stacks[id]?.removeAll { $0 === view } }
        stacks[display, default: []].append(view)
        // By age, because an old view can be told to start again late.
        stacks[display]?.sort { $0.number < $1.number }
        stacks[display]?.dropLast().forEach { $0.cover() }
    }

    func leave(_ user: EngineView) {
        users[ObjectIdentifier(user)] = nil
        for id in stacks.keys { stacks[id]?.removeAll { $0 === user } }
        if let current, !users.values.contains(where: { $0 === current }) {
            endCurrent(reason: "last view left")
        }
        // Whatever was behind it draws again, unless the whole run is over.
        for view in stacks.values.compactMap(\.last) where users[ObjectIdentifier(view)] === current { view.uncover() }
        Log.life.notice("live views: \(self.users.count, privacy: .public), footprint \(Log.footprintMB, format: .fixed(precision: 1), privacy: .public) MB")
    }

    func refreshLayout(of session: SaverSession) {
        let layout = CanvasLayout.current()
        guard layout != session.layout else { return }
        session.layout = layout
        Log.life.notice("layout changed, \(layout.slices.count, privacy: .public) displays")
    }

    private func endCurrent(reason: String) {
        guard let current else { return }
        Log.life.notice("session \(current.number, privacy: .public) ends: \(reason, privacy: .public)")
        self.current = nil
    }
}
