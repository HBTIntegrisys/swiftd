import AppKit

// Usage: tests offline | tests live <folder link> <folder with known-good copies>
var failures = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "  ok   " : "  FAIL ") + what); if !ok { failures += 1 } }

/// Stands in for Google so that failures can be staged.
final class FakeDrive: URLProtocol {
    struct File { var name: String; var data: Data; var ranges = true; var dropAt: Int?; var drops = 0; var lieCRC = false; var modified = "Tue, 08 Dec 2026 05:48:47 GMT"; var quota = false; var slow = false; var busy = 0 }
    static let lock = NSLock()
    static var files: [String: File] = [:]
    static var pages: [String: String] = [:]
    static var log: [(id: String, range: String?, method: String)] = []
    static func reset() { lock.withLock { files = [:]; pages = [:]; log = [] } }
    private let queue = DispatchQueue(label: "fake")
    private var stopped = false

    override class func canInit(with r: URLRequest) -> Bool { true }
    override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
    override func stopLoading() { queue.async { self.stopped = true } }
    override func startLoading() {
        let u = request.url!, q = URLComponents(url: u, resolvingAgainstBaseURL: false)!.queryItems ?? []
        let id = q.first { $0.name == "id" }?.value ?? u.pathComponents.dropLast().last ?? ""
        let range = request.value(forHTTPHeaderField: "Range")
        func html(_ s: String, _ code: Int = 200) {
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: u, statusCode: code, httpVersion: nil, headerFields: ["Content-Type": "text/html"])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(s.utf8)); client?.urlProtocolDidFinishLoading(self)
        }
        FakeDrive.lock.lock()
        FakeDrive.log.append((id, range, request.httpMethod ?? ""))
        let page = FakeDrive.pages[id], file = FakeDrive.files[id]
        FakeDrive.lock.unlock()
        if u.path.contains("embeddedfolderview") { return page.map { html($0) } ?? html("", 404) }
        guard let f = file else { return html("", 404) }
        if f.quota, range != "bytes=0-0" { return html("<style>x</style><p>Google Drive - Quota exceeded</p><p>Too many users have viewed or downloaded \(id) recently.</p>") }
        if f.busy > 0, range != "bytes=0-0", u.path.contains("download") { FakeDrive.lock.withLock { FakeDrive.files[id]!.busy -= 1 }; return html("<h1>Too many requests</h1>", 429) }
        if range == "bytes=0-0" {
            if f.data.isEmpty { return html("", 416) }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: u, statusCode: 206, httpVersion: nil, headerFields: ["Content-Disposition": "attachment; filename=\"\(f.name)\"", "Content-Range": "bytes 0-0/\(f.data.count)", "Last-Modified": f.modified])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: f.data.prefix(1)); client?.urlProtocolDidFinishLoading(self); return
        }
        var start = 0
        if let r = range, f.ranges, (request.value(forHTTPHeaderField: "If-Range") ?? f.modified) == f.modified { start = Int(r.dropFirst(6).dropLast())! }
        var h = ["Content-Disposition": "attachment; filename=\"\(f.name)\"", "Content-Length": "\(f.data.count - start)", "Last-Modified": f.modified]
        var crc = CRC32C(); crc.update(f.lieCRC ? Data("x".utf8) : f.data)
        if start > 0 { h["Content-Range"] = "bytes \(start)-\(f.data.count - 1)/\(f.data.count)" } else { h["x-goog-hash"] = "crc32c=" + crc.base64 }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: u, statusCode: start > 0 ? 206 : 200, httpVersion: nil, headerFields: h)!, cacheStoragePolicy: .notAllowed)
        send(id, f, start)
    }
    private func send(_ id: String, _ f: File, _ at: Int) {
        queue.asyncAfter(deadline: .now() + (f.slow ? 0.02 : 0.001)) {
            if self.stopped { return }
            if at >= f.data.count { self.client?.urlProtocolDidFinishLoading(self); return }
            if let d = f.dropAt, at >= d, FakeDrive.lock.withLock({ () -> Bool in
                guard FakeDrive.files[id]!.drops > 0 else { return false }
                FakeDrive.files[id]!.drops -= 1; return true }) {
                self.client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)); return
            }
            let end = min(at + 65536, f.data.count)
            self.client?.urlProtocol(self, didLoad: f.data.subdata(in: at..<end))
            self.send(id, f, end)
        }
    }
}

func randomData(_ n: Int) -> Data { var d = Data(count: n); d.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, n) }; return d }
func entry(_ href: String, _ name: String) -> String { "<div class=\"flip-entry\" id=\"e\"><a href=\"\(href)\"><div class=\"flip-entry-title\">\(name)</div></a></div>" }
func fileLink(_ id: String) -> String { "https://drive.google.com/file/d/\(id)/view" }
func folderLink(_ id: String) -> String { "https://drive.google.com/drive/folders/\(id)" }
func ID(_ c: Character) -> String { String(repeating: c, count: 20) }
func tree(_ u: URL) -> [String] { (FileManager.default.enumerator(atPath: u.path)?.allObjects as? [String] ?? []).sorted() }

@MainActor func wait(_ limit: Double = 60, _ done: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(limit)
    while !done() { if Date() > end { return false }; try? await Task.sleep(nanoseconds: 10_000_000) }
    return true
}

let testDefaults = UserDefaults(suiteName: "ddtest")!

@MainActor func tempDir() -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("ddtest-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u
}

@MainActor func offline() async {
    let client = DriveClient(protocolClasses: [FakeDrive.self])
    let log = AppLog(directory: tempDir())
    func engine(online: @escaping () -> Bool = { true }) -> Engine { Engine(client: client, usesScrolling: false, log: log, retryDelays: [0.3, 0.3], busyDelays: [0.4], defaults: testDefaults, isOnline: online) }
    var c = CRC32C(); c.update(Data("123456789".utf8))
    check(c.base64 == "4waSgw==", "checksum matches the published test value")
    print("links and names")
    check((try? parseLink("https://docs.google.com/document/u/0/d/\(ID("A"))/edit"))?.kind == .document, "document link with account number")
    check((try? parseLink("drive.google.com/open?id=\(ID("A"))"))?.kind == .unknown, "open?id= link without https")
    for bad in ["", "hello", "https://example.com/file/d/\(ID("A"))", "https://drive.google.com/drive/my-drive", "https://evil.com/?u=drive.google.com/folders/\(ID("A"))"] { check((try? parseLink(bad)) == nil, "rejects '\(bad.prefix(40))'") }
    check(safeName("../../evil.txt") == "_.._evil.txt" && safeName("..") == "untitled" && safeName("a/b:c") == "a_b_c", "names can't leave the folder")
    print("read-only guard")
    for (m, u) in [("POST", "https://drive.google.com/x"), ("DELETE", "https://drive.google.com/x"), ("GET", "http://drive.google.com/x"), ("GET", "https://evilgoogle.com/"), ("GET", "https://example.com/")] {
        var r = URLRequest(url: URL(string: u)!); r.httpMethod = m; check(!DriveClient.isAllowed(r), "blocks \(m) \(u)")
    }

    print("folder with subfolder, loop, quota, unsupported and a dropped connection")
    FakeDrive.reset()
    let a = randomData(700_000), b = randomData(900_000)
    FakeDrive.files = [ID("A"): .init(name: "a.mp4", data: a), ID("B"): .init(name: "b.mp4", data: b, dropAt: 400_000, drops: 2), ID("Q"): .init(name: "q.mp4", data: a, quota: true), ID("D"): .init(name: "Doc.docx", data: Data("doc".utf8))]
    FakeDrive.pages = [ID("F"): "<title>Top &amp; Co</title>" + entry(fileLink(ID("A")), "a.mp4") + entry(folderLink(ID("S")), "Sub") + entry(fileLink(ID("Q")), "q.mp4") + entry("https://docs.google.com/forms/d/\(ID("X"))/edit", "Form"),
                       ID("S"): "<title>Sub</title>" + entry(fileLink(ID("B")), "b.mp4") + entry("https://docs.google.com/document/d/\(ID("D"))/edit", "Doc") + entry(folderLink(ID("F")), "loop")]
    var dir = tempDir(), e = engine()
    e.start(link: folderLink(ID("F")), destination: dir)
    _ = await wait { !e.isRunning }
    print("   ", e.headline, "|", e.subline, "|", e.steps.map(\.detail))
    check(tree(dir) == ["Top & Co", "Top & Co/Sub", "Top & Co/Sub/Doc.docx", "Top & Co/Sub/b.mp4", "Top & Co/a.mp4"], "right files in right folders, no leftovers")
    check((try? Data(contentsOf: dir.appendingPathComponent("Top & Co/Sub/b.mp4"))) == b, "file that dropped twice is identical")
    check(FakeDrive.log.contains { $0.id == ID("B") && $0.range != nil && $0.range != "bytes=0-0" }, "dropped file continued instead of restarting")
    check(e.failedIndices.count == 2 && e.retryableCount == 1, "2 failures shown, only the quota one can be retried")
    FakeDrive.lock.withLock { FakeDrive.files[ID("Q")]!.quota = false }
    let before = FakeDrive.log.count
    e.retryFailed(); _ = await wait { !e.isRunning }
    check(e.failedIndices.count == 1 && tree(dir).contains("Top & Co/q.mp4"), "retry fetched the failed file into the same folder")
    check(!FakeDrive.log[before...].contains { $0.id == ID("A") }, "retry left finished files alone")
    e.start(link: folderLink(ID("F")), destination: dir); _ = await wait { !e.isRunning }
    check(tree(dir).contains("Top & Co (1)/a.mp4"), "second download never overwrites")
    check(FakeDrive.log.allSatisfy { $0.method == "GET" }, "only GET requests were sent")

    print("pause and resume")
    for (label, ranges) in [("server continues", true), ("server starts the file again", false)] {
        FakeDrive.reset(); dir = tempDir(); e = engine()
        let big = randomData(6_000_000)
        FakeDrive.files = [ID("A"): .init(name: "big.mp4", data: big, ranges: ranges, slow: true)]
        e.start(link: fileLink(ID("A")), destination: dir)
        for mark in [1_000_000, 3_000_000] {
            check(await wait { (e.items.first?.received ?? 0) > mark }, "\(label): reached \(mark / 1_000_000) MB")
            e.pause()
            try? await Task.sleep(nanoseconds: 400_000_000)
            let held = e.items[0].received, requests = FakeDrive.log.count
            try? await Task.sleep(nanoseconds: 800_000_000)
            check(e.isPaused && e.items[0].received == held && FakeDrive.log.count == requests && e.items[0].status == .paused, "\(label): nothing moves while paused at \(held)")
            e.resume()
        }
        e.pause(); e.resume(); e.pause(); e.resume()
        _ = await wait { !e.isRunning }
        check((try? Data(contentsOf: dir.appendingPathComponent("big.mp4"))) == big && e.items[0].status == .verified, "\(label): finished file is identical")
        check(tree(dir) == ["big.mp4"], "\(label): no leftovers")
        let ranged = FakeDrive.log.compactMap(\.range).filter { $0 != "bytes=0-0" }
        check(ranged.count >= 2, "\(label): asked to continue from \(ranged)")
    }
    print("file changes on Drive while paused")
    FakeDrive.reset(); dir = tempDir(); e = engine()
    FakeDrive.files = [ID("A"): .init(name: "big.mp4", data: randomData(4_000_000), slow: true)]
    e.start(link: fileLink(ID("A")), destination: dir)
    _ = await wait { (e.items.first?.received ?? 0) > 1_000_000 }
    e.pause(); try? await Task.sleep(nanoseconds: 300_000_000)
    let new = randomData(3_000_000)
    FakeDrive.lock.withLock { FakeDrive.files[ID("A")] = .init(name: "big.mp4", data: new, modified: "Wed, 09 Dec 2026 00:00:00 GMT") }
    e.resume(); _ = await wait { !e.isRunning }
    check((try? Data(contentsOf: dir.appendingPathComponent("big.mp4"))) == new && e.items[0].status == .verified, "gets the new version whole, not a mix")

    print("stop, also while paused")
    for pausedFirst in [false, true] {
        FakeDrive.reset(); dir = tempDir(); e = engine()
        FakeDrive.files = [ID("A"): .init(name: "a.mp4", data: a), ID("B"): .init(name: "b.mp4", data: randomData(5_000_000), slow: true)]
        FakeDrive.pages = [ID("F"): "<title>T</title>" + entry(fileLink(ID("A")), "a") + entry(fileLink(ID("B")), "b")]
        e.start(link: folderLink(ID("F")), destination: dir)
        _ = await wait { e.items.count == 2 && e.items[1].received > 500_000 }
        if pausedFirst { e.pause(); try? await Task.sleep(nanoseconds: 300_000_000) }
        e.stop()
        check(await wait(5) { !e.isRunning } && e.phase == .stopped && !e.isPaused, "stops promptly")
        check(tree(dir) == ["T", "T/a.mp4"], "finished file kept, unfinished one removed")
    }
    print("bad contents")
    FakeDrive.reset(); dir = tempDir(); e = engine()
    FakeDrive.files = [ID("A"): .init(name: "a.mp4", data: a, lieCRC: true)]
    e.start(link: fileLink(ID("A")), destination: dir); _ = await wait { !e.isRunning }
    check(e.items[0].status == .failed("Contents differ from Drive"), "same size but wrong contents is caught")
    check(e.items[0].retries == 2 && tree(dir) == ["a.mp4"], "bad copy was downloaded again twice, then left")
    FakeDrive.lock.withLock { FakeDrive.files[ID("A")]!.lieCRC = false }
    e.retryFailed(); _ = await wait { !e.isRunning }
    check(e.items[0].status == .verified && tree(dir) == ["a.mp4"], "retry replaces the bad copy")
    print("no access, empty folder")
    e.start(link: folderLink(ID("Z")), destination: dir); _ = await wait { !e.isRunning }
    check(e.phase == .couldNotStart && e.errorText?.hasPrefix("No access") == true, "private or missing folder explains itself")
    FakeDrive.pages[ID("E")] = "<title>Empty</title><div class=\"flip-list\"></div>"
    e.start(link: folderLink(ID("E")), destination: dir); _ = await wait { !e.isRunning }
    check(e.phase == .finished && e.headline == "This folder is empty", "empty folder")
    await newIn110(engine, log)
    await newIn120(engine, log)
    await newIn130(client, log)
    await newIn140(log)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
setvbuf(stdout, nil, _IONBF, 0)
Task { @MainActor in
    let args = CommandLine.arguments
    if args.count > 2, args[1] == "again" { await again(args[2]) } else if args.count > 3, args[1] == "hold" { await liveHold(args[2], URL(fileURLWithPath: args[3])) } else if args.count > 3, args[1] == "speed" { await speed(args[2], Double(args[3])!) } else if args.count > 2, args[1] == "update" { await realUpdate(URL(fileURLWithPath: args[2]), args.count > 3) } else if args.count > 2, args[1] == "full" { await full(Array(args.dropFirst(2))) } else if args.count > 3, args[1] == "ui" { await pictures(args[2], URL(fileURLWithPath: args[3])) } else if args.count > 3, args[1] == "live" { await live(args[2], URL(fileURLWithPath: args[3])) } else { await offline() }
    print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
    exit(failures == 0 ? 0 : 1)
}
app.run()
