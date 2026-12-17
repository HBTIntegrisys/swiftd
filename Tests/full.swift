import Foundation

/// Runs each link from start to verified, as the app does.
@MainActor func full(_ links: [String]) async {
    for l in links {
        let dir = tempDir(), e = Engine(log: AppLog(directory: tempDir()), defaults: testDefaults)
        e.start(link: l, destination: dir)
        _ = await wait(600) { !e.isRunning }
        print("   ", e.headline, "|", e.subline, "|", e.steps.map(\.detail), tree(dir))
        check(e.phase == .finished && e.failedIndices.isEmpty && e.savedCount == e.items.count, "finished and verified")
        for i in e.items { if case .failed(let why) = i.status { print("    row says:", why) } }
        try? FileManager.default.removeItem(at: dir)
    }
}

/// Real folder: download it, then continue it as a finished download.
@MainActor func again(_ link: String) async {
    let dir = tempDir(), recents = Recents(file: tempDir().appendingPathComponent("Recent.json"))
    for _ in 0..<2 {
        let e = Engine(log: AppLog(directory: tempDir()), recents: recents, defaults: testDefaults)
        e.start(link: link, destination: dir, continuing: recents.items.first)
        _ = await wait(200) { !e.isRunning }
        print("   ", e.headline, "|", e.subline, "|", e.steps.map(\.detail), formatTime(e.elapsed))
        check(e.failedIndices.isEmpty && e.savedCount == e.items.count && recents.items.first?.state == .finished, "fine")
    }
    print("   ", tree(dir).count, "entries"); try? FileManager.default.removeItem(at: dir)
}
