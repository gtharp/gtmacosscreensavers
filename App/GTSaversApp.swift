import SaverEngine
import SwiftUI

@main
enum Main {
    static func main() {
        // `GT Savers --still <folder> [seconds]` writes PNGs and quits.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--still"), args.count > i + 1 {
            do {
                let time = args.count > i + 2 ? Double(args[i + 2]) ?? 0 : 0
                let files = try StillRenderer.render(.testPattern, bundle: .main, time: time,
                                                     to: URL(filePath: args[i + 1]))
                files.forEach { print($0.path) }
            } catch {
                print("still failed: \(error)")
                exit(1)
            }
            return
        }
        GTSaversApp.main()
    }
}

struct GTSaversApp: App {
    var body: some Scene {
        Window("GT Savers", id: "main") {
            // Step 0 stand-in: both monitors' slices, side by side.
            HStack(spacing: 6) {
                ForEach(NSScreen.screens.indices, id: \.self) { EnginePreview(slice: $0).aspectRatio(16 / 9, contentMode: .fit) }
            }
            .padding(20)
            .frame(minWidth: 900, minHeight: 300)
        }
    }
}

struct EnginePreview: NSViewRepresentable {
    var slice: Int
    func makeNSView(context: Context) -> EngineView { EngineView(scene: .testPattern, bundle: .main, fixedSlice: slice) }
    func updateNSView(_ view: EngineView, context: Context) {}
}
