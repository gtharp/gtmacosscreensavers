import AppKit
import Metal
import UniformTypeIdentifiers

/// Renders each display's slice to a PNG without a window.
public enum StillRenderer {
    public static func render(_ kind: SceneKind, bundle: Bundle, time: Double, to folder: URL) throws -> [URL] {
        let gpu = try GPU.shared(bundle: bundle)
        let session = SaverSession(number: 1, seed: 0x5EED, start: 0,
                                   layout: .current(gapMM: SessionCenter.shared.gapMM))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try session.layout.slices.enumerated().map { index, slice in
            let image = try draw(kind, gpu: gpu, session: session, slice: slice, time: time)
            let url = folder.appending(path: "display-\(index + 1).png")
            guard let out = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { throw EngineError.allocation("png") }
            CGImageDestinationAddImage(out, image, nil)
            guard CGImageDestinationFinalize(out) else { throw EngineError.allocation("png") }
            return url
        }
    }

    private static func draw(_ kind: SceneKind, gpu: GPU, session: SaverSession,
                             slice: DisplaySlice, time: Double) throws -> CGImage {
        let device = gpu.device
        let scene = try kind.make(gpu: gpu, slice: slice, session: session, format: displayFormat)
        let size = slice.nativePixels
        let w = Int(size.width), h = Int(size.height)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: displayFormat, width: w, height: h, mipmapped: false)
        d.storageMode = .shared
        d.usage = .renderTarget
        guard let target = device.makeTexture(descriptor: d), let queue = device.makeMTL4CommandQueue(),
              let commands = device.makeCommandBuffer(), let allocator = device.makeCommandAllocator(),
              let done = device.makeSharedEvent() else { throw EngineError.allocation("still") }
        let residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
        residency.addAllocations(scene.allocations + [target])
        residency.commit()
        queue.addResidencySet(residency)

        commands.beginCommandBuffer(allocator: allocator)
        scene.draw(commands, into: target, frame: FrameInfo(time: time, slot: 0))
        commands.endCommandBuffer()
        queue.commit([commands])
        queue.signalEvent(done, value: 1)
        guard done.wait(untilSignaledValue: 1, timeoutMS: 5000) else { throw EngineError.allocation("still timed out") }

        let row = w * 4
        var bytes = Data(count: row * h)
        bytes.withUnsafeMutableBytes {
            target.getBytes($0.baseAddress!, bytesPerRow: row, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw EngineError.allocation("image") }
        return image
    }
}
