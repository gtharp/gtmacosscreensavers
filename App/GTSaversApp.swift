import SaverEngine
import SwiftUI

@main
enum Main {
    static func main() {
        #if !SHIP
        if CommandLine.arguments.contains("--still") { return still() }
        if CommandLine.arguments.contains("--clip") { return clip() }
        if CommandLine.arguments.contains(where: { $0 == "--try-update" || $0 == "--verify" }) { return tryUpdate() }
        #endif
        if CommandLine.arguments.contains("--check-for-updates") { return Updater.checkInBackground() }
        GTSaversApp.main()
    }
}

/// Each saver carries its own shaders, and the previews borrow them.
func shaders(_ kind: SceneKind) -> Bundle {
    let name = kind == .rain ? "GTRain" : "GTPipes"
    return Bundle.main.builtInPlugInsURL.flatMap { Bundle(url: $0.appending(path: "\(name).appex")) } ?? .main
}

struct GTSaversApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var installer = Installer()
    @State private var updater = Updater()

    var body: some Scene {
        Window("GT Savers", id: "main") {
            SettingsView(installer: installer, updater: updater)
                .task {
                    await installer.refresh()
                    await updater.checkIfDue()
                }
        }
        .windowResizability(.contentSize)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
