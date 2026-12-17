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
