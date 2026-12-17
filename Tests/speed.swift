import Foundation

/// Compares booster settings on a real folder: each runs for `seconds`, or until done.
@MainActor func speed(_ link: String, _ seconds: Double) async {
    for n in [1, 4, 8, 8, 4, 1] {
        let dir = tempDir(), log = AppLog(directory: tempDir()), e = Engine(log: log, defaults: testDefaults)
        e.setLimit(n); e.start(link: link, destination: dir)
        _ = await wait(300) { e.steps[2].state == .active || !e.isRunning }
        let t = Date()
        _ = await wait(seconds) { e.steps[2].state != .active }
        let s = Date().timeIntervalSince(t), bytes = e.items.reduce(Int64(0)) { $0 + $1.received }, files = e.savedCount
        e.stop(); _ = await wait { !e.isRunning }
        print(String(format: "%d at once: %.1f MB/s, %d files in %.1f s", n, Double(bytes) / 1_048_576 / s, files, s), log.entries.contains { $0.message.contains("Google is busy") } ? "BUSY" : "", e.failedIndices.isEmpty ? "" : "FAILED \(e.failedIndices.count)")
        try? FileManager.default.removeItem(at: dir)
    }
    testDefaults.removeObject(forKey: "filesAtOnce")
}
