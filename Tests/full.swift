import Foundation

/// Runs each link from start to verified, as the app does.
@MainActor func full(_ links: [String]) async {
    for l in links {
        let dir = tempDir(), e = Engine(log: AppLog(directory: tempDir()))
        e.start(link: l, destination: dir)
        _ = await wait(600) { !e.isRunning }
        print("   ", e.headline, "|", e.subline, "|", e.steps.map(\.detail), tree(dir))
        check(e.phase == .finished && e.failedIndices.isEmpty && e.savedCount == e.items.count, "finished and verified")
        try? FileManager.default.removeItem(at: dir)
    }
}
