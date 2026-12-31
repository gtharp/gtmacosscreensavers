import SaverEngine
import ScreenSaver

/// The one view both formats share: a ScreenSaverView holding an EngineView,
/// which starts and stops itself as it joins and leaves a window.
final class SaverHostView: ScreenSaverView {
    private let engineView: EngineView

    override init?(frame: NSRect, isPreview: Bool) {
        engineView = EngineView(scene: saverSceneKind, bundle: Bundle(for: SaverHostView.self))
        super.init(frame: frame, isPreview: isPreview)
        engineView.frame = bounds
        engineView.autoresizingMask = [.width, .height]
        addSubview(engineView)
    }

    required init?(coder: NSCoder) { nil }

    override func startAnimation() {
        super.startAnimation()
        Log.life.notice("startAnimation")
        engineView.resume()
    }

    // May never arrive; EngineView also stops when it leaves its window.
    override func stopAnimation() {
        Log.life.notice("stopAnimation")
        engineView.pause(reason: "stopAnimation")
        super.stopAnimation()
    }
}
