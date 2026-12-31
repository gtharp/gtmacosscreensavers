import AppKit
import SaverEngine
import ScreenSaver

/// Principal class. macOS makes and drops one per request, so it holds no state.
@objc(SaverExtension)
final class SaverExtension: ScreenSaverExtension {
    override init() {
        super.init()
        Log.life.notice("principal init pid=\(getpid(), privacy: .public) from \(Bundle.main.bundlePath, privacy: .public)")
    }
}

@objc(SaverViewController)
final class SaverViewController: ScreenSaverViewController {
    override func loadView() {
        Log.life.notice("loadView")
        // The host sizes the view later; it cannot tell us a frame or isPreview here.
        let view = SaverHostView(frame: .zero, isPreview: false) ?? NSView()
        view.autoresizingMask = [.width, .height]
        self.view = view
    }
}
