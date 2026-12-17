import AppKit

/// Real folder: pause while scrolling and twice inside a file, stop after three files, compare with known-good copies.
@MainActor func live(_ link: String, _ good: URL) async {
    let dir = tempDir(), e = Engine(log: AppLog(directory: tempDir()), defaults: testDefaults)
    defer { try? FileManager.default.removeItem(at: dir) }
    e.setLimit(1)
    e.start(link: link, destination: dir)
    _ = await wait(60) { e.steps[0].detail.hasPrefix("Scanning the folder, ") }
    print("   ", e.steps[0].detail)
    e.pause(); try? await Task.sleep(nanoseconds: 1_500_000_000)
    check(e.isPaused && e.steps[0].state == .active, "paused while scrolling"); e.resume()
    check(await wait(180) { e.steps[2].state == .active || !e.isRunning }, "reached the download step")
    print("   ", e.steps.map(\.detail), e.errorText ?? "")
    let known = (try? FileManager.default.contentsOfDirectory(atPath: good.path).filter { !$0.hasPrefix(".") }) ?? []
    check(e.items.count == known.count, "found \(e.items.count) files, \(known.count) expected")
    check(e.steps[0].detail.hasSuffix("end of folder reached"), "scrolling confirmed the count")
    for mark in [Int64(15_000_000), 40_000_000] {
        check(await wait(120) { e.items[0].received > mark }, "file 1 passed \(formatBytes(mark))")
        e.pause(); try? await Task.sleep(nanoseconds: 500_000_000)
        let held = e.items[0].received
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        check(e.items[0].received == held && e.isPaused, "held at \(formatBytes(held)) for 5 s: \(e.steps[2].detail)")
        e.resume()
        _ = await wait(60) { e.items[0].received != held }
        check(e.items[0].received > held, "continued upwards from \(formatBytes(held)) to \(formatBytes(e.items[0].received))")
    }
    check(await wait(300) { e.items[2].status == .downloaded || !e.isRunning }, "three files done")
    print("   ", e.headline, "|", e.subline)
    e.stop(); _ = await wait(10) { !e.isRunning }
    for i in 0..<3 {
        let u = e.items[i].saved!
        check(FileManager.default.contentsEqual(atPath: u.path, andPath: good.appendingPathComponent(e.items[i].name).path), "\(e.items[i].name) is identical to the known-good copy")
        let sum = try? Engine.checksum(u)
        check(sum != nil && sum == e.items[i].crc32c, "\(e.items[i].name) matches Drive's checksum")
    }
    check(!tree(dir).contains { $0.hasSuffix(".part") }, "no unfinished file left after Stop")
}

/// Real folder: 4 at once, pause, lower to 2, resume, and compare the first 4 files with known-good copies.
@MainActor func liveHold(_ link: String, _ good: URL) async {
    let dir = tempDir(), log = AppLog(directory: tempDir()), e = Engine(log: log, defaults: testDefaults)
    defer { try? FileManager.default.removeItem(at: dir); testDefaults.removeObject(forKey: "filesAtOnce") }
    e.setLimit(4); e.start(link: link, destination: dir)
    func moving() -> [Int] { e.items.indices.filter { e.items[$0].status == .downloading && e.items[$0].received > 2_000_000 } }
    check(await wait(200) { moving().count == 4 }, "4 files downloading together")
    let four = moving()
    e.pause(); e.setLimit(2); try? await Task.sleep(nanoseconds: 1_000_000_000)
    check(four.map { e.items[$0].status } == [.paused, .paused, .onHold, .onHold], "lower 2 on hold at \(formatBytes(e.items[four[2]].received)) and \(formatBytes(e.items[four[3]].received))")
    e.resume()
    check(await wait(200) { four.allSatisfy { e.items[$0].status == .downloaded } }, "all 4 finished")
    for i in four where e.items[i].status != .downloaded { print("    stuck:", e.items[i].name, e.items[i].status, e.items[i].received, e.items[i].size ?? -1); for m in log.entries where m.message.contains(e.items[i].name) || m.level != .info { print("     ", AppLog.line(m)) } }
    e.stop(); _ = await wait { !e.isRunning }
    for i in four where e.items[i].saved != nil { check(FileManager.default.contentsEqual(atPath: e.items[i].saved!.path, andPath: good.appendingPathComponent(e.items[i].name).path), "\(e.items[i].name) is identical") }
    for m in log.entries.map(\.message) where m.contains("hold") || m.contains("continues") { print("   ", m) }
}
