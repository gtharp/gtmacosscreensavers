import Metal
import CoreGraphics

public enum SceneKind: String, Sendable {
    case testPattern, rain, pipes

    func make(gpu: GPU, slice: DisplaySlice, session: SaverSession, format: MTLPixelFormat, pixels: CGSize) throws -> any SaverScene {
        switch self {
        case .testPattern: try TestPatternScene(gpu: gpu, slice: slice, session: session, format: format)
        case .pipes: try PipesScene(gpu: gpu, slice: slice, session: session, format: format, pixels: pixels)
        case .rain: try RainScene(gpu: gpu, slice: slice, session: session, format: format, pixels: pixels)
        }
    }
}

struct FrameInfo {
    var time: CFTimeInterval
    /// Which of the in-flight frames this is; index per-frame buffers with it.
    var slot: Int
    /// False when macOS has stopped reporting frames as shown.
    var confirmed = true
}

let framesInFlight = 3
let displayFormat = MTLPixelFormat.bgra8Unorm

/// Draws one display's slice. Shared simulation state belongs to the session.
protocol SaverScene: AnyObject {
    /// Everything the GPU touches that this scene owns.
    var allocations: [any MTLAllocation] { get }
    func draw(_ commands: any MTL4CommandBuffer, into target: any MTLTexture, frame: FrameInfo)
}
