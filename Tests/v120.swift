import Foundation

@MainActor func newIn120(_ engine: (@escaping () -> Bool) -> Engine, _ log: AppLog) async {
    var size = 2_600_000
    var data: [String: Data] = [:]
    func stage(_ ids: [Character], slow: Bool = true) {
        FakeDrive.reset(); data = [:]
        for c in ids { data[ID(c)] = randomData(size); FakeDrive.files[ID(c)] = .init(name: "\(c).mp4", data: data[ID(c)]!, slow: slow) }
        FakeDrive.pages = [ID("F"): "<title>T</title>" + ids.map { entry(fileLink(ID($0)), "\($0).mp4") }.joined()]
    }
    func busyNow(_ e: Engine) -> [Int] { e.items.indices.filter { e.items[$0].status == .downloading } }
    func identical(_ e: Engine) -> Bool { e.items.allSatisfy { i in i.status == .verified && (try? Data(contentsOf: i.saved!)) == data[i.ref.id] } }

    print("several files at once")
    for n in [1, 4, 8] {
        stage(Array("ABCDEGHIJ"), slow: false)
        let e = engine { true }, dir = tempDir()
        e.setLimit(n)
        var most = 0
        e.start(link: folderLink(ID("F")), destination: dir)
        _ = await wait { most = max(most, busyNow(e).count); return !e.isRunning }
        check(most == n && identical(e), "\(n) at once: never more than \(most), all 9 files identical")
    }
    check(engine { true }.limit == 8, "the choice is remembered")

    print("lowering it while paused")
    size = 7_000_000
    stage(Array("ABCDEGHI"))
    var e = engine { true }, dir = tempDir()
    e.setLimit(5)
    e.start(link: folderLink(ID("F")), destination: dir)
    _ = await wait { e.items.count == 8 && (0..<5).allSatisfy { e.items[$0].received > 300_000 } }
    e.setLimit(2); check(e.limit == 5, "can't be changed while downloading")
    e.pause(); try? await Task.sleep(nanoseconds: 300_000_000)
    e.setLimit(2)
    check((0..<8).map { e.items[$0].status } == [.paused, .paused, .onHold, .onHold, .onHold, .waiting, .waiting, .waiting], "top 2 stay first, the other 3 started files go on hold")
    e.setLimit(5); check(e.items[4].status == .paused, "dragging back takes them off hold"); e.setLimit(2)
    e.resume()
    try? await Task.sleep(nanoseconds: 400_000_000)
    let held = e.items[2].received, held4 = e.items[4].received
    try? await Task.sleep(nanoseconds: 300_000_000)
    check(busyNow(e) == [0, 1] && e.items[2].received == held && held > 300_000, "only the top 2 move, held files keep their part")
    var order: [Int] = [], most = 0
    _ = await wait { for i in busyNow(e) where !order.contains(i) { order.append(i) }; most = max(most, busyNow(e).count); return !e.isRunning }
    check(order == Array(0..<8) && most == 2, "held files resumed by themselves in list order \(order.map { $0 + 1 })")
    let ranges = FakeDrive.lock.withLock { FakeDrive.log.filter { $0.id == ID("E") }.compactMap(\.range).filter { $0 != "bytes=0-0" } }
    check(ranges == ["bytes=\(held4)-"], "a held file continued from byte \(held4)")
    check(identical(e) && !tree(dir).contains { $0.hasSuffix(".part") }, "all files identical, no leftovers")

    size = 2_600_000
    print("raising it while paused")
    stage(Array("ABCDEG")); e = engine { true }; dir = tempDir(); e.setLimit(1)
    e.start(link: folderLink(ID("F")), destination: dir)
    _ = await wait { e.items.count == 6 && e.items[0].received > 300_000 }
    e.pause(); e.setLimit(4); e.resume()
    check(await wait(5) { busyNow(e) == [0, 1, 2, 3] }, "4 files run after resuming")
    e.stop(); _ = await wait { !e.isRunning }
    check(tree(dir) == ["T"] && e.phase == .stopped, "stop removes every unfinished file")

    print("Google is busy")
    stage(Array("ABCDEG"), slow: false); e = engine { true }; dir = tempDir(); e.setLimit(4)
    FakeDrive.files[ID("B")]!.busy = 0
    let mark = log.entries.count
    e.start(link: folderLink(ID("F")), destination: dir)
    _ = await wait { e.steps[2].state == .active }
    FakeDrive.lock.withLock { for c in "CDEG" { FakeDrive.files[ID(c)]!.busy = 2 } }
    _ = await wait { !e.isRunning }
    let said = log.entries[mark...].map(\.message)
    check(identical(e) && e.items.allSatisfy { $0.retries == 0 }, "waits and finishes without using up retries")
    check(said.contains { $0.hasPrefix("Google is busy. Waiting") && $0.contains("Google said: Too many requests") }, "slows down and logs Google's words")

    print("limit on a file")
    stage(Array("AB"), slow: false); e = engine { true }; dir = tempDir(); FakeDrive.files[ID("A")]!.quota = true
    e.start(link: folderLink(ID("F")), destination: dir); _ = await wait { !e.isRunning }
    check(e.items[0].status == .failed(DriveError.quota("").localizedDescription) && e.items[1].status == .verified, "blocked file is named, the other is saved")
    check(log.files110().contains("Google said: Google Drive - Quota exceeded Too many users have viewed or downloaded … recently."), "log has Google's reply without the file ID")
    check(DriveError.refusal(403, "<p>Sorry, unusual traffic from your network</p>")?.isBusy == true && DriveError.refusal(403, "Forbidden") == .noAccess && DriveError.refusal(200, "<p>my quota notes</p>") == nil, "busy, no access and ordinary pages are told apart")

    print("requests per file")
    stage(Array("ABC"), slow: false); e = engine { true }
    e.start(link: folderLink(ID("F")), destination: tempDir()); _ = await wait { !e.isRunning }
    let asked = FakeDrive.lock.withLock { FakeDrive.log.filter { $0.id == ID("A") }.map(\.range) }
    check(asked == ["bytes=0-0", nil], "each file is downloaded once; its size costs 1 byte")
    stage(["A"], slow: false); FakeDrive.files[ID("A")]!.data = Data(); e = engine { true }
    e.start(link: fileLink(ID("A")), destination: tempDir()); _ = await wait { !e.isRunning }
    check(e.items[0].status == .verified && e.items[0].size == 0, "an empty file still works")
    testDefaults.removeObject(forKey: "filesAtOnce")
}
