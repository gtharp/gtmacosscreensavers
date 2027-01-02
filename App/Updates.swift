import AppKit
import Observation
import Security
import ServiceManagement
import UserNotifications

enum UpdateSchedule: String, CaseIterable {
    case weekly, monthly, never
    /// A little short, so that a check on the same weekday always counts as due.
    var interval: TimeInterval? {
        switch self {
        case .weekly: 6.5 * 86400
        case .monthly: 27.5 * 86400
        case .never: nil
        }
    }
}

/// "1.10" is newer than "1.9".
nonisolated func isNewer(_ a: String, than b: String) -> Bool {
    func parts(_ s: String) -> [Int] { s.drop { !$0.isNumber }.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 } }
    let x = parts(a), y = parts(b)
    for i in 0..<max(x.count, y.count) {
        let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
        if p != q { return p > q }
    }
    return false
}

/// Looks for a newer release on GitHub. macOS starts it once a week for a moment, so
/// nothing stays running. The request carries nothing about this Mac or its user.
@Observable
final class Updater {
    static let agentPlist = "Updates.plist"
    #if SHIP
    private static let latest = URL(string: "https://api.github.com/repos/gtharp/gtmacosscreensavers/releases/latest")!
    #else
    static var latest = URL(string: "https://api.github.com/repos/gtharp/gtmacosscreensavers/releases/latest")!
    #endif

    struct Release: Equatable, Sendable { var version: String, page: URL, download: URL? }
    enum State: Equatable { case idle, checking, upToDate, available(Release), installing, failed(String) }
    private(set) var state = State.idle

    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    private static let session = URLSession(configuration: .ephemeral)
    private let defaults = UserDefaults.standard

    var schedule = UserDefaults.standard.string(forKey: "updates.schedule").flatMap(UpdateSchedule.init) ?? .weekly {
        didSet {
            defaults.set(schedule.rawValue, forKey: "updates.schedule")
            keepAgent()
        }
    }

    private var isDue: Bool {
        guard let interval = schedule.interval else { return false }
        return Date.now.timeIntervalSince1970 - defaults.double(forKey: "updates.checked") > interval
    }

    /// macOS runs the agent from Applications only.
    private func keepAgent() {
        let path = Bundle.main.bundlePath
        guard path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/") else { return }
        let agent = SMAppService.agent(plistName: Self.agentPlist)
        if schedule == .never {
            if agent.status == .enabled { Task { try? await agent.unregister() } }
        } else if agent.status != .enabled {
            try? agent.register()
        }
    }

    func checkIfDue() async {
        keepAgent()
        if isDue { await check() }
    }

    func check() async {
        state = .checking
        do {
            let release = try await Self.newest()
            defaults.set(Date.now.timeIntervalSince1970, forKey: "updates.checked")
            state = if let release, isNewer(release.version, than: Self.version) { .available(release) } else { .upToDate }
        } catch {
            state = .failed("Could not reach GitHub.")
        }
    }

    /// Nil when nothing has been released yet.
    private static func newest() async throws -> Release? {
        struct Reply: Decodable {
            struct Asset: Decodable { var name: String, browser_download_url: URL }
            var tag_name: String, html_url: URL, assets: [Asset]
        }
        var request = URLRequest(url: latest, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("GT-Savers", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await Self.session.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200, nil: break // nil for a file, when testing
        case 404: return nil
        default: throw URLError(.badServerResponse)
        }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        return Release(version: reply.tag_name.trimmingCharacters(in: .letters), page: reply.html_url,
                       download: reply.assets.first { $0.name.hasSuffix(".zip") }?.browser_download_url)
    }

    // MARK: - Installing

    private struct Problem: LocalizedError { var errorDescription: String? }

    /// Fetches the release, makes sure it comes from the same developer, and swaps it in.
    func install(_ release: Release) async {
        guard let download = release.download else { NSWorkspace.shared.open(release.page); return }
        state = .installing
        let folder = FileManager.default.temporaryDirectory.appending(path: "GT Savers \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let (zip, response) = try await Self.session.download(from: download)
            defer { try? FileManager.default.removeItem(at: zip) }
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw Problem(errorDescription: "Could not download the update.")
            }
            guard await run("/usr/bin/ditto", ["-x", "-k", zip.path, folder.path]).status == 0 else { throw Problem(errorDescription: "The download is damaged.") }
            let app = folder.appending(path: "GT Savers.app")
            try Self.verify(app, newerThan: Self.version)
            try await Installer.replace(Bundle.main.bundleURL, with: app)
            try? FileManager.default.removeItem(at: folder) // relaunching ends this copy at once
            try await Installer.relaunch(Bundle.main.bundleURL)
        } catch {
            state = .failed("The update was not installed. \(error.localizedDescription)")
        }
    }

    /// Accepts only this app, signed by whoever signed the copy that is running.
    nonisolated static func verify(_ app: URL, newerThan version: String) throws {
        func check(_ status: OSStatus) throws {
            guard status == errSecSuccess else { throw Problem(errorDescription: "Its signature is not valid.") }
        }
        var me: SecCode?, mine: SecStaticCode?, info: CFDictionary?
        try check(SecCodeCopySelf([], &me))
        try check(SecCodeCopyStaticCode(me!, [], &mine))
        try check(SecCodeCopySigningInformation(mine!, SecCSFlags(rawValue: kSecCSSigningInformation), &info))
        let signing = info as? [CFString: Any]
        guard let team = signing?[kSecCodeInfoTeamIdentifier] as? String, let id = signing?[kSecCodeInfoIdentifier] as? String
        else { throw Problem(errorDescription: "This copy was built without a developer account, so it cannot update itself.") }

        var new: SecStaticCode?, rule: SecRequirement?
        try check(SecStaticCodeCreateWithPath(app as CFURL, [], &new))
        let text = "anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"\(team)\""
        try check(SecRequirementCreateWithString(text as CFString, [], &rule))
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        try check(SecStaticCodeCheckValidity(new!, flags, rule))
        guard let found = NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String,
              isNewer(found, than: version) else { throw Problem(errorDescription: "It is not newer than this one.") }
    }

    // MARK: - In the background

    /// What macOS runs each week: looks if it is time to, leaves a quiet note in
    /// Notification Centre if there is something new, and quits.
    static func checkInBackground() {
        Task {
            let updater = Updater()
            if updater.isDue {
                await updater.check()
                if case .available(let release) = updater.state { await tell(release) }
            }
            exit(0)
        }
        RunLoop.main.run()
    }

    private static func tell(_ release: Release) async {
        let center = UNUserNotificationCenter.current()
        // Provisional never interrupts and needs no permission.
        guard (try? await center.requestAuthorization(options: [.alert, .provisional])) == true else { return }
        let note = UNMutableNotificationContent()
        note.title = "GT Savers \(release.version) is ready"
        note.body = "Open GT Savers to update."
        try? await center.add(UNNotificationRequest(identifier: "update", content: note, trigger: nil))
    }
}
