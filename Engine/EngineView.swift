import AppKit
import Metal
import QuartzCore

/// Shows one display's slice of the canvas. Works in any window: it starts when
/// it has a window, a screen and a real size, and cleans up when it loses them.
public final class EngineView: NSView {
    private let kind: SceneKind
    private let bundle: Bundle
    /// Nil follows the window's screen. A number shows that display's slice
    /// instead, which is how the host app previews both monitors.
    private let fixedSlice: Int?

    /// Counts views as they are made, so the newest on a display can be told.
    let number: Int
    private static var made = 0

    private var session: SaverSession?
    private var renderer: DisplayRenderer?
    /// Made per renderer and removed with it: a Metal layer keeps about 130 MB of
    /// frames for as long as it lives.
    private var metalLayer: CAMetalLayer?
    private var configured: (slice: DisplaySlice, pixels: CGSize, layout: CanvasLayout)?
    private var paused = false
    private var screensAsleep = false
    /// Another view on the same display is in front of this one.
    private var covered = false
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    private weak var observedWindow: NSWindow?

    public init(scene: SceneKind, bundle: Bundle, fixedSlice: Int? = nil) {
        Self.made += 1
        number = Self.made
        kind = scene
        self.bundle = bundle
        self.fixedSlice = fixedSlice
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    isolated deinit { tearDown(reason: "deinit") }

    public override func makeBackingLayer() -> CALayer {
        let layer = CALayer()
        layer.backgroundColor = .black
        return layer
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            tearDown(reason: "left window")
        } else {
            observe()
            configure()
        }
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fitMetalLayer()
        // Stretch while a window is dragged, then draw at the new size.
        if !inLiveResize { configure() }
    }

    public override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        configure()
    }

    public func pause(reason: String) {
        guard !paused else { return }
        paused = true
        // macOS can keep this view for hours, so hold nothing while it is idle.
        release(reason: reason)
    }

    public func resume() {
        paused = false
        if let session, !SessionCenter.shared.isCurrent(session) { release(reason: "new session") }
        configure()
    }

    /// macOS can leave a Settings preview running full size behind the real
    /// screensaver. It draws nothing until the one in front has gone.
    func cover() {
        guard !covered else { return }
        covered = true
        dropRenderer()
        Log.life.notice("covered by a newer view, footprint \(Log.footprintMB, format: .fixed(precision: 1), privacy: .public) MB")
    }

    func uncover() {
        guard covered else { return }
        covered = false
        configure()
    }

    // MARK: -

    private func configure() {
        guard !paused, !covered, let window, bounds.width > 1, bounds.height > 1 else { return }
        let session = self.session ?? SessionCenter.shared.join(self)
        self.session = session
        SessionCenter.shared.refreshLayout(of: session)

        let slice: DisplaySlice?
        if let fixedSlice {
            slice = session.layout.slices.indices.contains(fixedSlice) ? session.layout.slices[fixedSlice] : nil
        } else {
            // The window starts on the main display and moves, so ask it, and
            // ask again whenever it reports a change.
            let id = window.screen.map(CanvasLayout.displayID)
            slice = session.layout.slices.first { $0.id == id }
        }
        guard let slice else {
            Log.life.notice("no screen yet for \(NSStringFromRect(window.frame), privacy: .public)")
            return
        }
        // All a display's pixels when filling it; only what is needed in a preview.
        let fills = fixedSlice == nil && bounds.width > slice.rect.width * 0.9
        let pixels = kind.drawnSize(fills ? slice.nativePixels : convertToBacking(bounds).size)
        if let configured, configured.slice == slice, configured.pixels == pixels, configured.layout == session.layout { return }

        dropRenderer()
        let began = CACurrentMediaTime()
        do {
            let metalLayer = CAMetalLayer(), part = session.part(for: slice)
            let new = try DisplayRenderer(layer: metalLayer, gpu: .shared(bundle: bundle), kind: kind,
                                          session: part.session, slice: part.slice, pixels: pixels)
            renderer = new
            self.metalLayer = metalLayer
            layer?.addSublayer(metalLayer)
            fitMetalLayer()
            configured = (slice, pixels, session.layout)
            Log.life.notice("""
            session \(session.number, privacy: .public) on \(slice.name, privacy: .public): view \(NSStringFromSize(self.bounds.size), privacy: .public) pt, \
            window \(NSStringFromRect(window.frame), privacy: .public), drawing \(NSStringFromSize(pixels), privacy: .public) px, slice \(NSStringFromRect(slice.rect), privacy: .public), \
            ready in \((CACurrentMediaTime() - began) * 1000, format: .fixed(precision: 0), privacy: .public) ms
            """)
            let visible = fixedSlice == nil || window.occlusionState.contains(.visible)
            if !screensAsleep, visible { new.start() }
            if fills { SessionCenter.shared.filled(slice.id, by: self) }
        } catch {
            Log.life.error("renderer failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func tearDown(reason: String) {
        clearObservers()
        release(reason: reason)
    }

    private func clearObservers() {
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        observedWindow = nil
    }

    private func dropRenderer() {
        renderer?.drain()
        renderer = nil
        metalLayer?.removeFromSuperlayer()
        metalLayer = nil
        configured = nil
    }

    private func fitMetalLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer?.frame = bounds
        CATransaction.commit()
    }

    private func release(reason: String) {
        dropRenderer()
        covered = false
        if session != nil {
            session = nil
            Log.life.notice("view released: \(reason, privacy: .public)")
            SessionCenter.shared.leave(self)
        }
    }

    private func observe() {
        guard let window else { return }
        if observedWindow === window, !observers.isEmpty { return }
        clearObservers()
        observedWindow = window
        func on(_ center: NotificationCenter, _ name: Notification.Name, _ object: Any? = nil,
                _ action: @escaping @MainActor (EngineView) -> Void) {
            let token = center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            }
            observers.append((center, token))
        }
        on(.default, NSWindow.didChangeScreenNotification, window) { $0.configure() }
        on(.default, NSWindow.didResizeNotification, window) { if !$0.inLiveResize { $0.configure() } }
        on(.default, NSApplication.didChangeScreenParametersNotification) { $0.configure() }
        on(.default, .displayControlsChanged) { $0.configure() }
        if kind == .rain {
            on(.default, .rainModeChanged) {
                $0.dropRenderer()
                $0.configure()
            }
        }
        if fixedSlice != nil {
            // A preview nobody can see costs nothing.
            on(.default, NSWindow.didChangeOcclusionStateNotification, window) {
                let seen = $0.window?.occlusionState.contains(.visible) == true
                if seen, !$0.screensAsleep { $0.renderer?.start() } else { $0.renderer?.stop() }
            }
        }

        let workspace = NSWorkspace.shared.notificationCenter
        on(workspace, NSWorkspace.screensDidSleepNotification) {
            $0.screensAsleep = true
            // Drop drawables and textures while the display is off instead of holding
            // hundreds of MB of GPU memory overnight.
            $0.dropRenderer()
            Log.life.notice("screens asleep, footprint \(Log.footprintMB, format: .fixed(precision: 1), privacy: .public) MB")
        }
        on(workspace, NSWorkspace.screensDidWakeNotification) {
            $0.screensAsleep = false
            $0.configure()
            let visible = $0.fixedSlice == nil || $0.window?.occlusionState.contains(.visible) == true
            if visible { $0.renderer?.start() }
            Log.life.notice("screens awake")
        }

        let distributed = DistributedNotificationCenter.default()
        for name in ["didstart", "willstop", "didstop"] {
            on(distributed, .init("com.apple.screensaver.\(name)")) { _ in
                Log.life.notice("heard screensaver.\(name, privacy: .public)")
            }
        }
        // A view still here a moment after the saver stopped is lingering.
        on(distributed, .init("com.apple.screensaver.willstop")) { view in
            Task { [weak view] in
                try? await Task.sleep(for: .seconds(2))
                // Not lingering if it has already joined a newer session.
                guard let view, let session = view.session, view.fixedSlice == nil,
                      !SessionCenter.shared.isCurrent(session) else { return }
                Log.life.notice("LINGERING 2 s after willstop, running=\(view.renderer?.isRunning ?? false, privacy: .public)")
                view.pause(reason: "lingering")
            }
        }
    }
}
