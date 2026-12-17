import AppKit
import CryptoKit

func fakeRelease(_ v: String) -> Data {
    let base = "https://github.com/HBTIntegrisys/swiftd/releases/download/v\(v)/"
    return try! JSONSerialization.data(withJSONObject: ["tag_name": "v\(v)", "html_url": "https://github.com/HBTIntegrisys/swiftd/releases/tag/v\(v)", "body": "Notes",
        "assets": [["name": "SwiftD-\(v).dmg", "browser_download_url": base + "SwiftD-\(v).dmg"], ["name": "SHA256SUMS.txt", "browser_download_url": base + "SHA256SUMS.txt"]]])
}

@MainActor func newIn110(_ engine: (@escaping () -> Bool) -> Engine, _ log: AppLog) async {
    func requests(_ id: String) -> Int { FakeDrive.lock.withLock { FakeDrive.log.filter { $0.id == id }.count } }
    func order() -> [String] { log.entries.map(\.message) }
    print("one file keeps failing")
    FakeDrive.reset()
    let d = randomData(600_000)
    FakeDrive.files = [ID("A"): .init(name: "a.mp4", data: d), ID("B"): .init(name: "b.mp4", data: d, dropAt: 300_000, drops: 99), ID("C"): .init(name: "c.mp4", data: d)]
    FakeDrive.pages = [ID("F"): "<title>T</title>" + ["A", "B", "C"].map { entry(fileLink(ID(Character($0))), $0.lowercased() + ".mp4") }.joined() + entry(fileLink(ID("N")), "n.mp4")]
    var dir = tempDir(), e = engine { true }, mark = log.entries.count
    e.start(link: folderLink(ID("F")), destination: dir)
    _ = await wait { !e.isRunning }
    let said = Array(order()[mark...])
    let cDone = said.firstIndex { $0.hasPrefix("c.mp4 downloaded") }, retry1 = said.firstIndex { $0.hasPrefix("b.mp4 retry 1 of 2 started") }
    check(cDone != nil && retry1 != nil && cDone! < retry1!, "went on to the next file before retrying")
    check(said.filter { $0.hasPrefix("b.mp4 retry") && $0.hasSuffix("started") }.count == 2, "retried exactly 2 times")
    check(e.items[1].status == .failed("Connection lost") && e.canRetryNow(e.items[1]), "then left for a manual retry")
    check(tree(dir) == ["T", "T/a.mp4", "T/c.mp4"], "no unfinished file left behind")
    check(FakeDrive.lock.withLock { FakeDrive.log.contains { $0.id == ID("B") && $0.range != nil && $0.range != "bytes=0-0" } }, "retry continued from where it stopped")
    check(e.items[3].status.isFailed && requests(ID("N")) == 1, "a file without access isn't retried automatically")
    FakeDrive.lock.withLock { FakeDrive.files[ID("B")]!.drops = 0; FakeDrive.files[ID("N")] = .init(name: "n.mp4", data: d) }
    let nBefore = requests(ID("N")), aBefore = requests(ID("A"))
    e.retry(e.items[1].id); _ = await wait { !e.isRunning }
    check(e.items[1].status == .verified && e.items[3].status.isFailed, "Retry on one row downloads only that file")
    check(requests(ID("N")) == nBefore && requests(ID("A")) == aBefore, "and asks Drive about nothing else")
    e.retryFailed(); _ = await wait { !e.isRunning }
    check(e.failedIndices.isEmpty && e.headline == "Download complete", "Retry all finishes the rest")

    print("retry one file while others are downloading")
    FakeDrive.reset(); dir = tempDir(); e = engine { true }
    FakeDrive.files = [ID("A"): .init(name: "a.mp4", data: d, slow: true), ID("B"): .init(name: "b.mp4", data: randomData(3_000_000), slow: true)]
    FakeDrive.pages = [ID("F"): "<title>T</title>" + entry(fileLink(ID("N")), "n.mp4") + entry(fileLink(ID("A")), "a.mp4") + entry(fileLink(ID("B")), "b.mp4")]
    e.start(link: folderLink(ID("F")), destination: dir)
    _ = await wait { e.items.count == 3 && e.items[2].received > 200_000 }
    FakeDrive.lock.withLock { FakeDrive.files[ID("N")] = .init(name: "n.mp4", data: d) }
    check(e.canRetryNow(e.items[0]), "Retry is offered during the download")
    e.retry(e.items[0].id); _ = await wait { !e.isRunning }
    check(e.items.allSatisfy { $0.status == .verified }, "it joins the queue and everything is verified")

    print("offline")
    FakeDrive.reset(); dir = tempDir()
    var online = true
    e = engine { online }
    FakeDrive.files = [ID("A"): .init(name: "a.mp4", data: d, dropAt: 300_000, drops: 99)]
    e.start(link: fileLink(ID("A")), destination: dir)
    _ = await wait { e.items.first?.status == .downloading }
    online = false
    _ = await wait { e.subline.hasPrefix("No internet") }
    try? await Task.sleep(nanoseconds: 600_000_000)
    check(e.isRunning && e.items[0].retries == 0, "waits for the connection without using up retries")
    FakeDrive.lock.withLock { FakeDrive.files[ID("A")]!.drops = 0 }
    online = true; _ = await wait { !e.isRunning }
    check(e.items[0].status == .verified, "then finishes")

    print("log")
    let text = log.files110()
    check(!text.contains(ID("F")) && !text.contains(ID("A")) && text.contains("link …FFFF"), "full Drive links are never written")
    check(text.contains("\tError\t") && text.contains("\tWarning\t"), "problems are marked")
    check(AppLog(directory: log.directory).entries.count == log.entries.count, "entries are still there after a restart")
    let odd = AppLog(directory: tempDir())
    odd.info("=HYPERLINK(\"x\"),é"); odd.error("two\nlines\tand tab")
    let csv = AppLog.csv(odd.entries)
    check(csv.contains("\"Info\",\"'=HYPERLINK(\"\"x\"\"),é\"\r\n") && csv.hasPrefix("\u{FEFF}Date,Time,Level,Message\r\n"), "CSV quotes text and disarms formulas")
    check(AppLog.text(odd.entries).split(separator: "\n").count == 2, "each entry stays on one line")
    let old = odd.directory.appendingPathComponent("SwiftD-2020-01-01.log"), other = odd.directory.appendingPathComponent("mine.txt")
    try! "x".write(to: old, atomically: true, encoding: .utf8); try! "x".write(to: other, atomically: true, encoding: .utf8)
    _ = AppLog(directory: odd.directory)
    check(!FileManager.default.fileExists(atPath: old.path) && FileManager.default.fileExists(atPath: other.path), "logs past 14 days go, other files stay")

    print("updates")
    check(Updater.isNewer("1.10.0", than: "1.9.9") && !Updater.isNewer("1.1.0", than: "1.1.0") && !Updater.isNewer("1.0.9", than: "1.1.0"), "versions compare as numbers")
    check(!Updater.allows(URL(string: "http://github.com/x")!) && !Updater.allows(URL(string: "https://evilgithub.com/x")!) && Updater.allows(URL(string: "https://release-assets.githubusercontent.com/x")!), "only GitHub addresses are used")
    let defaults = UserDefaults(suiteName: "ddtest")!
    defaults.removeObject(forKey: "lastUpdateCheck")
    var asked = 0
    let u = Updater(app: tempDir(), current: "1.1.0", log: log, defaults: defaults) { _, _ in asked += 1; return fakeRelease("1.1.0") }
    await u.checkDaily(); await u.checkDaily()
    check(asked == 1 && u.state == .idle, "checks once a day, quietly")
    await u.check(); check(u.state == .upToDate, "menu check says it's up to date")
    let bad = Updater(app: tempDir(), current: "1.1.0", log: log, defaults: defaults) { _, _ in throw UpdateError.unreachable }
    await bad.check(); check(bad.state == .failed(UpdateError.unreachable.localizedDescription), "menu check explains a failure")
}

extension AppLog {
    func files110() -> String {
        tree(directory).filter { $0.hasSuffix(".log") }.map { try! String(contentsOf: directory.appendingPathComponent($0), encoding: .utf8) }.joined()
    }
}

/// Updates a spare copy of the app: from local files in `folder`, or from GitHub itself.
@MainActor func realUpdate(_ folder: URL, _ github: Bool) async {
    let app = folder.appendingPathComponent("SwiftD.app"), log = AppLog(directory: tempDir()), defaults = UserDefaults(suiteName: "ddtest")!
    func version() -> String { NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String ?? "?" }
    let start = version()
    if !github {
        let dmg = try! Data(contentsOf: folder.appendingPathComponent("new.dmg")), v = "1.1.0"
        for (what, sum) in [("wrong checksum", "00"), ("good checksum", SHA256.hash(data: dmg).map { String(format: "%02x", $0) }.joined())] {
            let u = Updater(app: app, current: start, log: log, defaults: defaults) { url, _ in
                url == Updater.latest ? fakeRelease(v) : url.lastPathComponent == "SHA256SUMS.txt" ? Data("\(sum)  SwiftD-\(v).dmg\n".utf8) : dmg
            }
            await u.check()
            let ok = await u.install()
            if what == "wrong checksum" { check(!ok && version() == start, "wrong checksum: refused, app untouched") }
            else { check(ok && version() == v, "good checksum: \(start) became \(version())") }
        }
    } else {
        let u = Updater(app: app, current: start, log: log, defaults: defaults)
        await u.check(); print("   ", u.state)
        check(await u.install(), "installed from GitHub"); check(version() != start, "\(start) became \(version())")
    }
    for e in log.entries { print("   ", AppLog.line(e)) }
    check(tree(folder).filter { !$0.contains("/") }.allSatisfy { ["SwiftD.app", "new.dmg"].contains($0) }, "nothing left beside the app")
}
