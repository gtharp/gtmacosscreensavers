internal import SharedTypes
import simd

struct PipePalette {
    var name: String
    var wall: SIMD3<Float>
    var tint: SIMD3<Float>
    var finishes: [PipeFinish]

    private enum Kind: Float { case enamel, polished, brushed, glass }
    private static func f(_ k: Kind, _ r: Float, _ g: Float, _ b: Float, _ rough: Float) -> PipeFinish {
        PipeFinish(colour: [r, g, b, 1], kind: k.rawValue, roughness: rough, pad: .zero)
    }

    // Colours are linear light, not sRGB.
    // Mostly black metal that only shows where light catches it, and one warm accent.
    static let midnight = PipePalette(name: "Midnight", wall: [0.0028, 0.0030, 0.0036], tint: [0.72, 0.86, 1.0], finishes: [
        f(.polished, 0.20, 0.21, 0.23, 0.06), f(.enamel, 0.010, 0.011, 0.013, 0.20),
        f(.brushed, 0.30, 0.31, 0.34, 0.30), f(.enamel, 0.62, 0.060, 0.018, 0.28),
        f(.polished, 0.26, 0.27, 0.30, 0.05), f(.enamel, 0.012, 0.016, 0.026, 0.20),
        f(.glass, 0.34, 0.52, 0.72, 0.04),
    ])
}
