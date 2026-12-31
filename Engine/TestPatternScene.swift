import AppKit
import Metal

/// Step 0 pattern: a line, ring and sweep that cross the gap, a gap ruler, and
/// fine text and stripes for judging sharpness.
final class TestPatternScene: SaverScene {
    /// Mirrors `TestUniforms` in TestPattern.metal.
    private struct Uniforms {
        var sliceOrigin: SIMD2<Float>
        var sliceSize: SIMD2<Float>
        var canvas: SIMD2<Float>
        var pixels: SIMD2<Float>
        var panelPixels: SIMD2<Float>
        var time: Float
        var pointsPerMM: Float
        var leftNeighbour: UInt32
        var rightNeighbour: UInt32
        var seedHue: Float
        var confirmed: Float
    }

    private let slice: DisplaySlice
    private let session: SaverSession
    private let pipeline: any MTLRenderPipelineState
    private let buffers: [any MTLBuffer]
    private let tables: [any MTL4ArgumentTable]
    private let labels: any MTLTexture

    var allocations: [any MTLAllocation] { buffers + [labels] }

    init(gpu: GPU, slice: DisplaySlice, session: SaverSession, format: MTLPixelFormat) throws {
        self.slice = slice
        self.session = session
        pipeline = try gpu.fullscreenPipeline(fragment: "testPatternFragment", format: format)
        buffers = try (0..<framesInFlight).map { _ in
            guard let b = gpu.device.makeBuffer(length: MemoryLayout<Uniforms>.stride, options: .storageModeShared)
            else { throw EngineError.allocation("uniforms") }
            return b
        }
        let d = MTL4ArgumentTableDescriptor()
        d.maxBufferBindCount = 1
        d.maxTextureBindCount = 1
        tables = try (0..<framesInFlight).map { _ in try gpu.device.makeArgumentTable(descriptor: d) }
        labels = try Self.drawLabels(gpu: gpu, slice: slice, session: session, size: slice.nativePixels)
    }

    func draw(_ commands: any MTL4CommandBuffer, into target: any MTLTexture, frame: FrameInfo) {
        let pass = MTL4RenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }

        let r = slice.rect
        var u = Uniforms(sliceOrigin: [Float(r.minX), Float(r.minY)], sliceSize: [Float(r.width), Float(r.height)],
                         canvas: [Float(session.layout.size.width), Float(session.layout.size.height)],
                         pixels: [Float(target.width), Float(target.height)],
                         panelPixels: [Float(slice.nativePixels.width), Float(slice.nativePixels.height)],
                         time: Float(frame.time), pointsPerMM: Float(slice.pointsPerMM),
                         leftNeighbour: slice.hasLeftNeighbour ? 1 : 0, rightNeighbour: slice.hasRightNeighbour ? 1 : 0,
                         seedHue: Float(session.seed % 360) / 360, confirmed: frame.confirmed ? 1 : 0)
        let buffer = buffers[frame.slot]
        buffer.contents().copyMemory(from: &u, byteCount: MemoryLayout<Uniforms>.size)
        let table = tables[frame.slot]
        table.setAddress(buffer.gpuAddress, index: 0)
        table.setTexture(labels.gpuResourceID, index: 0)

        encoder.setRenderPipelineState(pipeline)
        encoder.setArgumentTable(table, stages: .fragment)
        encoder.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    // MARK: - Labels

    /// Text is drawn once per size with Core Graphics, at 1:1 pixels.
    private static func drawLabels(gpu: GPU, slice: DisplaySlice, session: SaverSession, size: CGSize) throws -> any MTLTexture {
        let w = Int(size.width), h = Int(size.height)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { throw EngineError.allocation("labels") }
        // Draw in this display's points, y down.
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: size.width / slice.rect.width, y: -size.height / slice.rect.height)
        let old = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        defer { NSGraphicsContext.current = old }

        func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ weight: NSFont.Weight = .regular,
                  right: Bool = false) {
            let string = NSAttributedString(string: s, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight), .foregroundColor: NSColor.white,
            ])
            string.draw(at: CGPoint(x: right ? x - string.size().width : x, y: y))
        }
        let native = "\(Int(slice.nativePixels.width)) × \(Int(slice.nativePixels.height))"
        // Clear of the ruler, which runs down whichever edge meets a neighbour.
        let x: CGFloat = slice.hasLeftNeighbour ? 1500 : 120
        text(slice.name, x, 70, 44, .semibold)
        text("Panel \(native), \(slice.refreshRate) Hz. Session \(session.number), seed \(String(session.seed, radix: 16))", x, 128, 24)

        text("Drawn at \(w) × \(h), gap \(Int(session.layout.gapMM)) mm", x + 150, 965, 26, .semibold)
        text("The quick brown fox jumps over 0123456789  ｱｲｳｴｵ ｶｷｸｹｺ ﾊﾋﾌﾍﾎ", x + 150, 1018, 13)
        text("The quick brown fox jumps over 0123456789  ｱｲｳｴｵ ｶｷｸｹｺ ﾊﾋﾌﾍﾎ", x + 150, 1042, 10)

        for i in 0..<16 {
            let y = 230 + CGFloat(i) * 64
            if slice.hasRightNeighbour {
                text("\(i * 2) mm", slice.rect.width - 215, y + 186, 22, .medium, right: true)
            }
            if slice.hasLeftNeighbour {
                text("\(i * 2) mm", 215, y - CGFloat(i * 2) * slice.pointsPerMM - 214, 22, .medium)
            }
        }
        guard let data = ctx.data else { throw EngineError.allocation("labels") }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: false)
        d.storageMode = .shared
        d.usage = .shaderRead
        guard let texture = gpu.device.makeTexture(descriptor: d) else { throw EngineError.allocation("labels") }
        texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: ctx.bytesPerRow)
        return texture
    }
}
