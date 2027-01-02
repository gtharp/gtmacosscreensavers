import Accelerate
import AppKit
import Metal

/// The current time and date as a texture for the rain to hide: letters in red,
/// a wide soft halo in green. Redrawn when the minute changes.
final class ClockText {
    private static let width = 1024, height = 512
    private let textures: [any MTLTexture]
    private var current = 0
    private var shown = ""
    private let time = DateFormatter(), date = DateFormatter()

    var allocations: [any MTLAllocation] { textures }
    /// Safe to bind even before anything is drawn.
    var texture: any MTLTexture { textures[current] }

    init(gpu: GPU) throws {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg8Unorm, width: Self.width, height: Self.height, mipmapped: false)
        d.storageMode = .shared
        d.usage = .shaderRead
        // One more than the GPU can still be reading.
        textures = try (0...framesInFlight).map { _ in
            guard let t = gpu.device.makeTexture(descriptor: d) else { throw EngineError.allocation("clock") }
            return t
        }
        time.locale = .autoupdatingCurrent
        time.timeZone = .autoupdatingCurrent
        time.setLocalizedDateFormatFromTemplate("jjmm") // 12 or 24 hour, as set on this Mac
        time.amSymbol = ""
        time.pmSymbol = ""
        date.locale = .autoupdatingCurrent
        date.timeZone = .autoupdatingCurrent
        date.setLocalizedDateFormatFromTemplate("EEEddMMM")
    }

    /// True when the text changed.
    func update(_ now: Date = .now) -> Bool {
        var clock = time.string(from: now).trimmingCharacters(in: .whitespaces)
        if clock.prefix(while: \.isNumber).count == 1 { clock = "0" + clock }
        let day = date.string(from: now).uppercased().replacingOccurrences(of: ",", with: "")
        guard clock + day != shown else { return false }
        shown = clock + day
        current = (current + 1) % textures.count
        draw(clock, day)
        return true
    }

    private func draw(_ clock: String, _ day: String) {
        let w = Self.width, h = Self.height
        var ink = [UInt8](repeating: 0, count: w * h)
        ink.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            /// Fills `box`, in pixels from the bottom left.
            func line(_ text: String, _ box: CGRect, _ weight: NSFont.Weight) {
                let font = NSFont.monospacedSystemFont(ofSize: 200, weight: weight)
                let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white])
                let line = CTLineCreateWithAttributedString(string)
                let b = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                guard b.width > 0 else { return }
                let s = min(box.width / b.width, box.height / b.height)
                ctx.saveGState()
                ctx.translateBy(x: box.midX, y: box.midY)
                ctx.scaleBy(x: s, y: s)
                ctx.textPosition = CGPoint(x: -b.midX, y: -b.midY)
                CTLineDraw(line, ctx)
                ctx.restoreGState()
            }
            line(clock, CGRect(x: 52, y: 212, width: 920, height: 262), .bold)
            line(day, CGRect(x: 52, y: 38, width: 920, height: 140), .heavy)
        }
        let letters = Self.blurred(ink, w, h, 2), halo = Self.blurred(ink, w, h, 26)
        var out = [UInt8](repeating: 0, count: w * h * 2)
        for i in 0..<w * h {
            out[i * 2] = letters[i]
            out[i * 2 + 1] = halo[i]
        }
        textures[current].replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: out, bytesPerRow: w * 2)
    }

    /// Two passes of a box blur using vImage.
    private static func blurred(_ source: [UInt8], _ w: Int, _ h: Int, _ r: Int) -> [UInt8] {
        let kernel = UInt32(2 * r + 1)
        let flags = vImage_Flags(kvImageEdgeExtend)
        var a = source, b = [UInt8](repeating: 0, count: w * h)
        let tempBytes = a.withUnsafeMutableBufferPointer { srcPtr in
            b.withUnsafeMutableBufferPointer { dstPtr in
                var src = vImage_Buffer(data: srcPtr.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
                var dst = vImage_Buffer(data: dstPtr.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
                return vImageBoxConvolve_Planar8(&src, &dst, nil, 0, 0, kernel, kernel, 0, flags | vImage_Flags(kvImageGetTempBufferSize))
            }
        }
        var temp = [UInt8](repeating: 0, count: max(tempBytes, 0))
        for _ in 0..<2 {
            a.withUnsafeMutableBufferPointer { srcPtr in
                b.withUnsafeMutableBufferPointer { dstPtr in
                    temp.withUnsafeMutableBytes { scratch in
                        var src = vImage_Buffer(data: srcPtr.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
                        var dst = vImage_Buffer(data: dstPtr.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
                        _ = vImageBoxConvolve_Planar8(&src, &dst, scratch.baseAddress, 0, 0, kernel, kernel, 0, flags)
                    }
                }
            }
            swap(&a, &b)
        }
        return a
    }
}
