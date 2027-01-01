import AppKit
import Metal
import QuartzCore

/// Drives one display: its own display link, queue and frame pacing. Queues are
/// not shared, because waiting for one display's drawable would stall the other.
final class DisplayRenderer: NSObject, @MainActor CAMetalDisplayLinkDelegate {
    private let layer: CAMetalLayer
    private let gpu: GPU
    private let session: SaverSession
    private let scene: any SaverScene
    private let stats: FrameStats

    private let queue: any MTL4CommandQueue
    private let commands: any MTL4CommandBuffer
    private let allocators: [any MTL4CommandAllocator]
    private let residency: any MTLResidencySet
    private let finished: any MTLSharedEvent
    private var frame: UInt64 = 0
    private var silent = false
    private let name: String
    private var link: CAMetalDisplayLink?

    /// Refreshes per drawn frame: 1 at 60 Hz, 2 at 120 Hz.
    private let refreshesPerFrame: Int
    private let refreshRate: Int
    private var lastTarget = 0.0

    static let frameRate = 60

    init(layer: CAMetalLayer, gpu: GPU, kind: SceneKind, session: SaverSession,
         slice: DisplaySlice, pixels: CGSize) throws {
        self.layer = layer
        self.gpu = gpu
        self.session = session
        name = slice.name
        refreshRate = max(slice.refreshRate, 1)
        refreshesPerFrame = max(1, Int((Double(refreshRate) / Double(Self.frameRate)).rounded()))
        stats = FrameStats(label: "s\(session.number) \(slice.name)")
        scene = try kind.make(gpu: gpu, slice: slice, session: session, format: displayFormat, pixels: pixels)

        let device = gpu.device
        guard let queue = device.makeMTL4CommandQueue(), let commands = device.makeCommandBuffer(),
              let finished = device.makeSharedEvent() else { throw EngineError.allocation("queue") }
        self.queue = queue
        self.commands = commands
        self.finished = finished
        allocators = try (0..<framesInFlight).map { _ in
            guard let a = device.makeCommandAllocator() else { throw EngineError.allocation("allocator") }
            return a
        }
        residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
        residency.addAllocations(scene.allocations)
        residency.commit()

        layer.device = device
        layer.pixelFormat = displayFormat
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.framebufferOnly = true
        layer.isOpaque = true
        layer.maximumDrawableCount = framesInFlight
        layer.contentsGravity = .resize
        layer.drawableSize = pixels
        if refreshesPerFrame > 1 {
            // Sent straight to a 120 Hz display, a 60 fps layer loses most of its
            // frames after a minute or so. Anything on top makes macOS composite it.
            let veil = CALayer()
            veil.frame = CGRect(x: 0, y: 0, width: 4, height: 4)
            veil.backgroundColor = CGColor(gray: 1, alpha: 0.02)
            layer.addSublayer(veil)
        }
        queue.addResidencySet(residency)
        queue.addResidencySet(layer.residencySet)
        super.init()
    }

    func start() {
        guard link == nil else { return }
        let link = CAMetalDisplayLink(metalLayer: layer)
        link.delegate = self
        // Take every refresh and draw on every nth, so frames fall on whole
        // refreshes at any rate. On the 120 Hz display some still show one refresh
        // late when they finish close to macOS's deadline (about 4% over 4 minutes).
        let hz = Float(refreshRate)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: hz, maximum: hz, preferred: hz)
        link.preferredFrameLatency = 2
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate() // also takes it off the run loop
        link = nil
    }

    var isRunning: Bool { link != nil }

    /// Lets the GPU finish before our buffers go; Metal 4 does not retain them.
    func drain() {
        stop()
        if frame > 0 { _ = finished.wait(untilSignaledValue: frame, timeoutMS: 200) }
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        let target = update.targetPresentationTimestamp
        guard target - lastTarget > (Double(refreshesPerFrame) - 0.5) / Double(refreshRate) else { return }
        lastTarget = target
        stats.callback(at: CACurrentMediaTime())
        let next = frame + 1
        if next > UInt64(framesInFlight),
           !finished.wait(untilSignaledValue: next - UInt64(framesInFlight), timeoutMS: 4) {
            stats.skipped()
            return
        }
        frame = next
        let slot = Int(frame % UInt64(framesInFlight))
        // Every display times its frame from when it will be seen, so both agree.
        let time = max(0, target - session.start)

        let unconfirmed = stats.unconfirmed(at: CACurrentMediaTime())
        if (unconfirmed > 0.5) != silent {
            silent.toggle()
            Log.perf.notice("\(self.name, privacy: .public): frames \(self.silent ? "no longer" : "again", privacy: .public) confirmed at \(time, format: .fixed(precision: 1), privacy: .public) s")
        }

        let drawable = update.drawable
        allocators[slot].reset()
        commands.beginCommandBuffer(allocator: allocators[slot])
        scene.draw(commands, into: drawable.texture, frame: FrameInfo(time: time, slot: slot, confirmed: !silent))
        commands.endCommandBuffer()

        let stats = stats
        let options = MTL4CommitOptions()
        options.addFeedbackHandler { @Sendable feedback in
            stats.gpu(feedback.gpuEndTime - feedback.gpuStartTime, failed: feedback.error != nil)
        }
        drawable.addPresentedHandler { @Sendable in stats.presented(at: $0.presentedTime, target: target) }

        queue.waitForDrawable(drawable)
        queue.commit([commands], options: options)
        queue.signalDrawable(drawable)
        queue.signalEvent(finished, value: frame)
        // Plain present only: display-link drawables throw on present(at:).
        drawable.present()
    }
}
