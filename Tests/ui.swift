import SwiftUI

/// Shows the real window, runs a real folder, and saves pictures of it.
@MainActor func pictures(_ link: String, _ out: URL) async {
    let dir = tempDir(), e = Engine()
    defer { try? FileManager.default.removeItem(at: dir) }
    let w = NSWindow(contentRect: NSRect(x: 100, y: 60, width: 640, height: 780), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    w.title = "Drive Downloader"
    w.contentView = NSHostingView(rootView: ContentView(engine: e, link: link))
    w.ignoresMouseEvents = true
    w.orderFrontRegardless()
    func shot(_ name: String) async {
        try? await Task.sleep(nanoseconds: 500_000_000)
        let v = w.contentView!, r = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
        v.cacheDisplay(in: v.bounds, to: r)
        try? r.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name + ".png"))
    }
    await shot("1-ready")
    if !link.isEmpty {
    e.start(link: link, destination: dir)
    _ = await wait(60) { e.steps[0].detail.hasPrefix("Scrolling,") }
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
        FakeDrive.files[id] = .init(name: "C\(3850 + i).MP4", data: randomData(200_000), quota: i == 20)
        page += entry(fileLink(id), "C\(3850 + i).MP4")
    }
    FakeDrive.pages[ID("F")] = page
    let f = Engine(client: DriveClient(protocolClasses: [FakeDrive.self]), usesScrolling: false)
    w.contentView = NSHostingView(rootView: ContentView(engine: f, link: folderLink(ID("F"))))
    w.orderFrontRegardless()
    f.start(link: folderLink(ID("F")), destination: dir)
    _ = await wait { !f.isRunning }
    await shot("6-problem")
    FakeDrive.lock.withLock { for k in FakeDrive.files.keys { FakeDrive.files[k]!.quota = false } }
    f.retryFailed(); _ = await wait { !f.isRunning }
    await shot("7-complete")
    w.close()
}
