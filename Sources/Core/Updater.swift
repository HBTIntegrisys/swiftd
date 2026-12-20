import AppKit
import CryptoKit

struct Release: Equatable {
    var version: String
    var notes: String
    var page: URL
    var installer: URL
    var checksums: URL
}

enum UpdateError: LocalizedError, Equatable {
    case unreachable, badRelease, badDownload, notInstalled, replace(String)
    var errorDescription: String? {
        switch self {
        case .unreachable: return "Couldn't reach GitHub. Check your connection and try again."
        case .badRelease: return "The latest release isn't ready yet. Try again later."
        case .badDownload: return "The update didn't pass its checks, so it wasn't installed."
        case .notInstalled: return "Move SwiftD to the Applications folder and open it from there, then update."
        case .replace(let why): return "Couldn't replace the app: \(why)"
        }
    }
}

/// Checks SwiftD's GitHub releases and replaces the app with a newer one when asked.
@MainActor
final class Updater: ObservableObject {
    enum State: Equatable { case idle, checking, upToDate, available(Release), installing(Release, Double), failed(String) }

    @Published private(set) var state: State = .idle
    let current: String
    private let app: URL
    private let log: AppLog
    private let defaults: UserDefaults
    private let fetch: Fetch
    typealias Fetch = (URL, @escaping (Double) -> Void) async throws -> Data

    static let latest = URL(string: "https://api.github.com/repos/HBTIntegrisys/swiftd/releases/latest")!

    init(app: URL = Bundle.main.bundleURL,
         current: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
         log: AppLog? = nil, defaults: UserDefaults = .standard, fetch: @escaping Fetch = Updater.download) {
        self.app = app
        self.current = current
        self.log = log ?? .shared
        self.defaults = defaults
        self.fetch = fetch
    }

    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    /// At most once a day, and silent unless there is something new.
    func checkDaily() async {
        guard defaults.object(forKey: "checkUpdatesDaily") as? Bool ?? true else { return }
        guard Date().timeIntervalSince1970 - defaults.double(forKey: "lastUpdateCheck") > 86400 else { return }
        await check(quietly: true)
    }

    func check(quietly: Bool = false) async {
        if case .installing = state { return }
        if state == .checking { return }
        state = .checking
        do {
            let release = try Updater.parse(try await fetch(Updater.latest) { _ in })
            defaults.set(Date().timeIntervalSince1970, forKey: "lastUpdateCheck")
            if Updater.isNewer(release.version, than: current) {
                log.info("SwiftD \(release.version) is available, this is \(current)")
                state = .available(release)
            } else {
                log.info("SwiftD \(current) is up to date")
                state = quietly ? .idle : .upToDate
            }
        } catch {
            log.warning("Update check failed. \(error.localizedDescription)")
            state = quietly ? .idle : .failed(error.localizedDescription)
        }
    }

    /// Hides the bar until the next daily check.
    func later() {
        if case .installing = state { return }
        state = .idle
    }

    nonisolated static func parse(_ data: Data) throws -> Release {
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = j["tag_name"] as? String, let m = firstMatch("^v(\\d+\\.\\d+\\.\\d+)$", tag),
              let page = (j["html_url"] as? String).flatMap(URL.init), page.host == "github.com",
              let assets = j["assets"] as? [[String: Any]] else { throw UpdateError.badRelease }
        func asset(_ name: String) -> URL? {
            assets.first { $0["name"] as? String == name }.flatMap { $0["browser_download_url"] as? String }.flatMap(URL.init)
        }
        guard let dmg = asset("SwiftD-\(m[1]).dmg"), let sums = asset("SHA256SUMS.txt"), allows(dmg), allows(sums) else { throw UpdateError.badRelease }
        return Release(version: m[1], notes: j["body"] as? String ?? "", page: page, installer: dmg, checksums: sums)
    }

    /// Downloads, checks and swaps in the new app. Returns true when a restart is needed.
    func install() async -> Bool {
        guard case .available(let release) = state else { return false }
        state = .installing(release, 0)
        log.info("Updating from \(current) to \(release.version)")
        do {
            guard canReplace else { throw UpdateError.notInstalled }
            let sums = String(decoding: try await fetch(release.checksums) { _ in }, as: UTF8.self)
            let dmg = try await fetch(release.installer) { f in
                Task { @MainActor in if case .installing = self.state { self.state = .installing(release, f) } }
            }
            let sum = SHA256.hash(data: dmg).map { String(format: "%02x", $0) }.joined()
            guard sums.split(separator: "\n").contains(where: { $0.split(separator: " ").map(String.init) == [sum, "SwiftD-\(release.version).dmg"] })
            else { throw UpdateError.badDownload }
            let target = app
            try await Task.detached { try Updater.swap(dmg, version: release.version, into: target) }.value
            log.info("SwiftD \(release.version) installed, restarting")
            return true
        } catch {
            log.error("Update failed. \(error.localizedDescription)")
            state = .failed(error.localizedDescription)
            return false
        }
    }

    /// macOS runs an app from a hidden read-only copy until it is moved out of the disk image or Downloads.
    private var canReplace: Bool {
        app.pathExtension == "app" && !app.path.contains("/AppTranslocation/")
            && FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path)
            && FileManager.default.isWritableFile(atPath: app.path)
    }

    nonisolated private static func swap(_ dmg: Data, version: String, into app: URL) throws {
        let files = FileManager.default
        let work = files.temporaryDirectory.appendingPathComponent("SwiftD-update-" + UUID().uuidString)
        let mount = work.appendingPathComponent("image"), image = work.appendingPathComponent("SwiftD.dmg")
        defer { try? files.removeItem(at: work) }
        do {
            try files.createDirectory(at: mount, withIntermediateDirectories: true)
            try dmg.write(to: image)
        } catch { throw UpdateError.replace(error.localizedDescription) }
        guard run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, image.path]) else { throw UpdateError.badDownload }
        defer { _ = run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mount.path]) }
        let new = mount.appendingPathComponent("SwiftD.app")
        guard let info = NSDictionary(contentsOf: new.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == "local.swiftd", info["CFBundleShortVersionString"] as? String == version,
              run("/usr/bin/codesign", ["--verify", "--strict", "--deep", new.path]) else { throw UpdateError.badDownload }
        do {
            let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
            defer { try? files.removeItem(at: staging) }
            let copy = staging.appendingPathComponent("SwiftD.app")
            try files.copyItem(at: new, to: copy)
            _ = try files.replaceItemAt(app, withItemAt: copy)
        } catch { throw UpdateError.replace(error.localizedDescription) }
    }

    @discardableResult
    nonisolated private static func run(_ tool: String, _ arguments: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// Opens the new version as soon as this one has quit.
    func restart() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open \"$2\"", "sh", "\(ProcessInfo.processInfo.processIdentifier)", app.path]
        do { try p.run() } catch {
            log.error("Couldn't restart. \(error.localizedDescription)")
            state = .failed("SwiftD was updated. Quit and open it again to use the new version.")
            return
        }
        NSApp.terminate(nil)
    }

    nonisolated static func allows(_ url: URL) -> Bool {
        guard url.scheme == "https", let h = url.host?.lowercased() else { return false }
        return h == "api.github.com" || h == "github.com" || h.hasSuffix(".githubusercontent.com")
    }

    nonisolated static func download(_ url: URL, _ progress: @escaping (Double) -> Void) async throws -> Data {
        var r = URLRequest(url: url)
        r.setValue("SwiftD", forHTTPHeaderField: "User-Agent")
        var data = Data(), total: Int64 = 0
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        do {
            try await DriveClient.perform(r, session: session, allows: { $0.httpMethod == "GET" && $0.url.map(allows) == true }, onResponse: { h in
                guard h.statusCode == 200 else { throw UpdateError.unreachable }
                total = h.expectedContentLength
                return true
            }, onData: { d in
                data.append(d)
                guard data.count < 200 << 20 else { throw UpdateError.badDownload }
                if total > 0 { progress(Double(data.count) / Double(total)) }
            })
        } catch let e as UpdateError { throw e } catch { throw UpdateError.unreachable }
        return data
    }
}
