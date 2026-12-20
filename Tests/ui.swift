import SwiftUI

/// Shows the real window, runs a real folder, and saves pictures of it.
@MainActor func pictures(_ link: String, _ out: URL) async {
    let dir = tempDir(), log = AppLog(directory: tempDir()), e = Engine(log: log, defaults: testDefaults)
    let defaults = UserDefaults(suiteName: "ddtest")!
    defaults.set(Date().timeIntervalSince1970, forKey: "lastUpdateCheck")
    let account = Account(auth: GoogleAuth(store: MemoryStore(), clientStore: MemoryStore()), log: log)
    let recents = Recents(file: tempDir().appendingPathComponent("Recent.json"))
    let updater = Updater(app: dir, current: "1.1.0", log: log, defaults: defaults) { _, _ in fakeRelease("1.2.0") }
    func host<V: View>(_ v: V) -> NSView { let h = NSHostingView(rootView: v); if #available(macOS 14, *) { h.sceneBridgingOptions = .all }; return h }
    defer { try? FileManager.default.removeItem(at: dir) }
    let w = NSWindow(contentRect: NSRect(x: 100, y: 60, width: 660, height: 900), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    w.title = "SwiftD"
    w.contentView = host( ContentView(engine: e, updater: updater, recents: recents, account: account, link: link))
    w.ignoresMouseEvents = true
    w.orderFrontRegardless()
    func shot(_ name: String) async {
        try? await Task.sleep(nanoseconds: 500_000_000)
        let v = w.contentView!.superview!, r = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
        v.cacheDisplay(in: v.bounds, to: r)
        try? r.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name + ".png"))
    }
    await shot("1-ready")
    if !link.isEmpty {
    e.start(link: link, destination: dir)
    _ = await wait(60) { e.steps[0].detail.hasPrefix("Scanning the folder, ") }
    print("   ", e.steps[0].detail); await shot("2-finding")
    _ = await wait(180) { e.steps[1].state != .notStarted || !e.isRunning }
    print("   ", e.steps[0].detail)
    check(e.items.count == 102 && e.steps[0].detail.hasSuffix("end of folder reached"), "scrolled past 50 to all 102")
    _ = await wait(180) { e.current == 14 || !e.isRunning }
    try? await Task.sleep(nanoseconds: 1_000_000_000)
    print("    window", w.frame.size)
    await shot("3-downloading")
    e.pause(); await shot("4-paused")
    e.resume(); e.stop(); _ = await wait(10) { !e.isRunning }
    await shot("5-stopped")
    w.close()
    }

    FakeDrive.reset()
    var page = "<title>Trip</title>"
    for i in 0..<30 {
        let id = String(format: "FILE%016d", i)
        FakeDrive.files[id] = .init(name: "C\(3850 + i).MP4", data: randomData(200_000), dropAt: i == 17 ? 70_000 : nil, drops: i == 17 ? 99 : 0, quota: i == 20)
        page += entry(fileLink(id), "C\(3850 + i).MP4")
    }
    FakeDrive.pages[ID("F")] = page
    let f = Engine(client: DriveClient(protocolClasses: [FakeDrive.self]), usesScrolling: false, log: log, retryDelays: [0.3, 2.5], defaults: testDefaults)
    w.contentView = host(ContentView(engine: f, updater: updater, recents: recents, account: account, link: folderLink(ID("F"))))
    w.orderFrontRegardless()
    f.start(link: folderLink(ID("F")), destination: dir)
    _ = await wait { f.items.count == 30 && f.items[17].status == .willRetry(2) }
    await shot("5-willretry")
    _ = await wait { !f.isRunning }
    await shot("6-problem")
    FakeDrive.lock.withLock { for k in FakeDrive.files.keys { FakeDrive.files[k]!.quota = false; FakeDrive.files[k]!.drops = 0 } }
    f.retryFailed(); _ = await wait { !f.isRunning }
    await shot("7-complete")
    await updater.check(); await shot("8-update"); updater.later()
    let ready: () -> MemoryStore = { let m = MemoryStore(); m.item = ("SECRET1234", "123-ab8nsbn.apps.googleusercontent.com"); return m }
    let signed = Account(auth: GoogleAuth(store: { let m = MemoryStore(); m.item = ("R", "name@example.com"); return m }(), clientStore: ready()), log: log)
    let withClient = Account(auth: GoogleAuth(store: MemoryStore(), clientStore: ready()), log: log)
    w.contentView = host(ContentView(engine: f, updater: updater, recents: recents, account: account, link: folderLink(ID("F")), section: .account)); await shot("15-account-out")
    w.contentView = host(ContentView(engine: f, updater: updater, recents: recents, account: withClient, link: folderLink(ID("F")), section: .account)); await shot("15b-client-ready")
    w.contentView = host(ContentView(engine: f, updater: updater, recents: recents, account: signed, link: folderLink(ID("F")), section: .account)); await shot("16-account-in")
    w.contentView = host(ContentView(engine: f, updater: updater, recents: recents, account: signed, link: folderLink(ID("F")), section: .general)); await shot("17-general")
    FakeDrive.reset()
    page = "<title>Trip</title>"
    for i in 0..<12 {
        let id = String(format: "FILE%016d", i)
        FakeDrive.files[id] = .init(name: "C\(3850 + i).MP4", data: randomData(3_000_000 + i * 900_000), slow: true)
        page += entry(fileLink(id), "C\(3850 + i).MP4")
    }
    FakeDrive.pages[ID("F")] = page
    let h = Engine(client: DriveClient(protocolClasses: [FakeDrive.self]), usesScrolling: false, log: log, recents: recents, defaults: testDefaults)
    h.setLimit(5)
    w.contentView = host(ContentView(engine: h, updater: updater, recents: recents, account: account, link: folderLink(ID("F"))))
    h.start(link: folderLink(ID("F")), destination: dir)
    _ = await wait { h.items.count == 12 && h.items[4].received > 1_400_000 }
    await shot("10-five"); h.pause(); h.setLimit(2); await shot("11-hold"); h.resume(); await shot("12-two")
    h.stop(); _ = await wait { !h.isRunning }
    try? await Task.sleep(nanoseconds: 300_000_000); await shot("13-stopped")
    var done = recents.items[0]; done.id = UUID(); done.driveID = ID("G"); done.link = folderLink(ID("G")); done.title = "Invoices"; done.isFinished = true; done.parts = []; done.total = done.files.count; done.destination = NSHomeDirectory() + "/Documents/Accounts"; recents.save(done)
    var gone = done; gone.id = UUID(); gone.driveID = ID("H"); gone.link = folderLink(ID("H")); gone.title = "Outdoor"; gone.root = "/nowhere"; gone.destination = NSHomeDirectory() + "/Documents/Video Editing/projects"; recents.save(gone)
    let m = NSWindow(contentRect: NSRect(x: 100, y: 60, width: 470, height: 260), styleMask: [.titled], backing: .buffered, defer: false)
    m.ignoresMouseEvents = true; m.contentView = NSHostingView(rootView: RecentMenu(recents: recents) { _ in }); m.orderFrontRegardless()
    try? await Task.sleep(nanoseconds: 500_000_000)
    let mv = m.contentView!, mr = mv.bitmapImageRepForCachingDisplay(in: mv.bounds)!; mv.cacheDisplay(in: mv.bounds, to: mr)
    try? mr.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("14-menu.png")); m.close()
    w.close()
    let l = NSWindow(contentRect: NSRect(x: 100, y: 60, width: 720, height: 480), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    l.title = "SwiftD logs"; l.ignoresMouseEvents = true
    l.contentView = host(LogView(log: log))
    l.orderFrontRegardless()
    try? await Task.sleep(nanoseconds: 800_000_000)
    let v = l.contentView!.superview!, r = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
    v.cacheDisplay(in: v.bounds, to: r)
    try? r.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("9-logs.png"))
    l.close()
}
