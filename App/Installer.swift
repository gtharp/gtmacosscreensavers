import AppKit
import Observation
import ServiceManagement

/// Runs one of macOS's own tools and returns what it printed.
@discardableResult
nonisolated func run(_ tool: String, _ arguments: [String]) async -> (status: Int32, output: String) {
    await Task.detached {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }.value
}

/// Puts the app where macOS looks for screensavers, tells macOS about them, and can
/// take everything away again.
@Observable
final class Installer {
    enum State { case unknown, elsewhere, ready, missing }
    private(set) var state = State.unknown
    private(set) var busy = false
    var problem: String?

    private static let home = URL(filePath: "/Applications/GT Savers.app")
    private static let registeredKey = "registered"
    private let bundle = Bundle.main.bundleURL
    private var savers: [URL] {
        ["GTRain", "GTPipes"].map { bundle.appending(path: "Contents/PlugIns/\($0).appex") }
    }
    private var build: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] ?? "") (\(info?["CFBundleVersion"] ?? "")) \(bundle.path)"
    }

    /// Checks that macOS knows both savers, and tells it again after a move or an update.
    func refresh() async {
        guard bundle.path.hasPrefix("/Applications/") || bundle.path.hasPrefix(NSHomeDirectory() + "/Applications/") else {
            state = .elsewhere
            return
        }
        if UserDefaults.standard.string(forKey: Self.registeredKey) != build { return await register() }
        state = await isRegistered() ? .ready : .missing
    }

    private func isRegistered() async -> Bool {
        let lines = await run("/usr/bin/pluginkit", ["-mADv", "-p", "com.apple.screensaver"]).output.split(separator: "\n")
        return savers.allSatisfy { saver in
            lines.contains { !$0.hasPrefix("-") && !$0.hasPrefix("!") && $0.hasSuffix("\t" + saver.path) }
        }
    }

    /// Also run by "Repair".
    func register() async {
        busy = true
        defer { busy = false }
        for saver in savers { await run("/usr/bin/pluginkit", ["-a", saver.path]) }
        // Copies already running keep the old code, and the wallpaper service
        // remembers old savers. macOS starts both again by itself.
        await run("/usr/bin/pkill", ["-x", "GTRain|GTPipes"])
        await run("/usr/bin/killall", ["WallpaperAgent"])
        for _ in 0..<10 {
            if await isRegistered() {
                UserDefaults.standard.set(build, forKey: Self.registeredKey)
                state = .ready
                return
            }
            try? await Task.sleep(for: .seconds(0.5))
        }
        state = .missing
    }

    /// Copies the app to Applications and carries on from there.
    func moveToApplications() async {
        busy = true
        defer { busy = false }
        do {
            let files = FileManager.default
            let new = files.temporaryDirectory.appending(path: "GT Savers \(UUID().uuidString).app")
            defer { try? files.removeItem(at: new) }
            try files.copyItem(at: bundle, to: new)
            try await Self.replace(Self.home, with: new)
            try await Self.relaunch(Self.home)
        } catch {
            problem = "The app could not be moved. Drag it to the Applications folder instead. (\(error.localizedDescription))"
        }
    }

    static func replace(_ app: URL, with new: URL) async throws {
        // By now macOS has checked the download, or the updater has.
        await run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", new.path])
        if FileManager.default.fileExists(atPath: app.path) {
            _ = try FileManager.default.replaceItemAt(app, withItemAt: new)
        } else {
            try FileManager.default.moveItem(at: new, to: app)
        }
    }

    static func relaunch(_ app: URL) async throws {
        let options = NSWorkspace.OpenConfiguration()
        options.createsNewApplicationInstance = true
        _ = try await NSWorkspace.shared.openApplication(at: app, configuration: options)
        NSApplication.shared.terminate(nil)
    }

    func openSystemSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension")!)
    }

    /// Takes away the savers, the update check, the settings and the app.
    func uninstall() async {
        busy = true
        try? await SMAppService.agent(plistName: Updater.agentPlist).unregister()
        for saver in savers { await run("/usr/bin/pluginkit", ["-r", saver.path]) }
        await run("/usr/bin/pkill", ["-x", "GTRain|GTPipes"])
        if let group = Bundle.main.object(forInfoDictionaryKey: "SaversGroup") as? String {
            UserDefaults(suiteName: group)?.removePersistentDomain(forName: group)
        }
        if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
        do {
            try await NSWorkspace.shared.recycle([bundle])
            await run("/usr/bin/killall", ["WallpaperAgent"])
            NSApp.terminate(nil)
        } catch {
            busy = false
            problem = "The savers are removed. Drag GT Savers from Applications to the Trash to finish."
        }
    }
}
