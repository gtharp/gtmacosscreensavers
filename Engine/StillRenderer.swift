#if !SHIP // for looking and measuring; left out of what people download
import AppKit
import AVFoundation
import Metal
import Synchronization
import UniformTypeIdentifiers

/// Renders each display's slice to a PNG without a window.
public enum StillRenderer {
    /// `companion` shows the time with it, `into` seconds after it began to appear.
    public static func render(_ kind: SceneKind, bundle: Bundle, time: Double, companion: Companion? = nil,
                              into: Double = 5, strength: Float = 0.55, seed: UInt32 = 0x5EED, frames: Int = 1,
                              to folder: URL) throws -> [URL] {
        RainControls.shared.strength = strength
        if let companion { RainControls.shared.showNow(companion, at: time - into) }
        let gpu = try GPU.shared(bundle: bundle)
        let session = SaverSession(number: 1, seed: seed, start: 0,
                                   layout: .current())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try session.layout.slices.enumerated().map { index, slice in
            let image = try draw(kind, gpu: gpu, session: session.part(for: slice).session, slice: session.part(for: slice).slice, time: time, frames: frames)
            let url = folder.appending(path: "display-\(index + 1).png")
            guard let out = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { throw EngineError.allocation("png") }
            CGImageDestinationAddImage(out, image, nil)
            guard CGImageDestinationFinalize(out) else { throw EngineError.allocation("png") }
            return url
        }
    }

    private static func draw(_ kind: SceneKind, gpu: GPU, session: SaverSession,
                             slice: DisplaySlice, time: Double, frames: Int) throws -> CGImage {
        let out = try Offscreen(kind, gpu: gpu, session: session, slice: slice, size: kind.drawnSize(slice.nativePixels))
        // The last frame is the still. Earlier ones only settle the GPU's clock,
        // so the time reported is a fair one.
        for i in 1...max(frames, 1) { try out.draw(time: time - Double(frames - i) / 60) }
        if frames > 1 {
            let t = out.gpuTimes.withLock { $0.suffix(frames / 2).sorted() }
            if !t.isEmpty { print(String(format: "%@: %d x %d, GPU %.1f ms median, %.1f ms worst", slice.name, out.width, out.height, t[t.count / 2] * 1000, t.last! * 1000)) }
        }
        let row = out.width * 4
        var bytes = Data(count: row * out.height)
        bytes.withUnsafeMutableBytes { out.read(into: $0.baseAddress!, bytesPerRow: row) }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: out.width, height: out.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw EngineError.allocation("image") }
        return image
    }

    /// Writes a 30 fps movie of one display. `companion` shows the time with it, one second in.
    public static func clip(_ kind: SceneKind, bundle: Bundle, time: Double, seconds: Double, companion: Companion? = nil,
                            strength: Float = 0.55, seed: UInt32 = 0x5EED, display: Int = 0, size: CGSize, to url: URL) throws {
        let gpu = try GPU.shared(bundle: bundle)
        let session = SaverSession(number: 1, seed: seed, start: 0, layout: .current())
        guard !session.layout.slices.isEmpty else { throw EngineError.allocation("display") }
        RainControls.shared.strength = strength
        if let companion { RainControls.shared.showNow(companion, at: time + 1) }
        let slice = session.layout.slices[min(display, session.layout.slices.count - 1)]
        let part = session.part(for: slice)
        let out = try Offscreen(kind, gpu: gpu, session: part.session, slice: part.slice, size: size)

        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: out.width, AVVideoHeightKey: out.height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 24_000_000],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: out.width, kCVPixelBufferHeightKey as String: out.height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? EngineError.allocation("movie") }
        writer.startSession(atSourceTime: .zero)
        for i in 0..<Int(seconds * 30) {
            try out.draw(time: time + Double(i) / 30)
            while !input.isReadyForMoreMediaData { usleep(1000) }
            var buffer: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
                  let buffer else { throw EngineError.allocation("movie frame") }
            CVPixelBufferLockBaseAddress(buffer, [])
            out.read(into: CVPixelBufferGetBaseAddress(buffer)!, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
            else { throw writer.error ?? EngineError.allocation("movie frame") }
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { @Sendable in done.signal() }
        done.wait()
        if let error = writer.error { throw error }
    }
}

/// Draws a scene into memory, one finished frame at a time.
private final class Offscreen {
    let width, height: Int
    nonisolated let gpuTimes = GPUTimes()
    private let scene: any SaverScene
    private let target: any MTLTexture
    private let queue: any MTL4CommandQueue
    private let commands: any MTL4CommandBuffer
    private let allocator: any MTL4CommandAllocator
    private let residency: any MTLResidencySet
    private let done: any MTLSharedEvent
    private var count = 0

    init(_ kind: SceneKind, gpu: GPU, session: SaverSession, slice: DisplaySlice, size: CGSize) throws {
        let device = gpu.device
        (width, height) = (Int(size.width), Int(size.height))
        scene = try kind.make(gpu: gpu, slice: slice, session: session, format: displayFormat, pixels: size)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: displayFormat, width: width, height: height, mipmapped: false)
        d.storageMode = .shared
        d.usage = .renderTarget
        guard let target = device.makeTexture(descriptor: d), let queue = device.makeMTL4CommandQueue(),
              let commands = device.makeCommandBuffer(), let allocator = device.makeCommandAllocator(),
              let done = device.makeSharedEvent() else { throw EngineError.allocation("offscreen") }
        (self.target, self.queue, self.commands, self.allocator, self.done) = (target, queue, commands, allocator, done)
        residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
        residency.addAllocations(scene.allocations + [target])
        residency.commit()
        queue.addResidencySet(residency)
    }

    func draw(time: Double) throws {
        count += 1
        allocator.reset()
        commands.beginCommandBuffer(allocator: allocator)
        scene.draw(commands, into: target, frame: FrameInfo(time: time, slot: count % framesInFlight))
        commands.endCommandBuffer()
        let options = MTL4CommitOptions()
        let times = gpuTimes
        options.addFeedbackHandler { @Sendable f in
            let seconds = f.gpuEndTime - f.gpuStartTime
            times.withLock { $0.append(seconds) }
        }
        queue.commit([commands], options: options)
        queue.signalEvent(done, value: UInt64(count))
        guard done.wait(untilSignaledValue: UInt64(count), timeoutMS: 5000) else { throw EngineError.allocation("offscreen timed out") }
    }

    func read(into bytes: UnsafeMutableRawPointer, bytesPerRow: Int) {
        target.getBytes(bytes, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
    }
}

private nonisolated final class GPUTimes: Sendable {
    private let values = Mutex<[Double]>([])
    func withLock<T: Sendable>(_ body: @Sendable (inout [Double]) -> T) -> T { values.withLock { body(&$0) } }
}
#endif
