import Foundation

@MainActor func newIn130(_ client: DriveClient, _ log: AppLog) async {
    let file = tempDir().appendingPathComponent("SwiftD/Recent.json")
    let size = 3_000_000
    var data: [String: Data] = [:]
    // A new Recents and Engine each time, as after quitting and opening SwiftD again.
    func open() -> (Engine, Recents) { let r = Recents(file: file); return (Engine(client: client, usesScrolling: false, log: log, recents: r, retryDelays: [0.2, 0.2], busyDelays: [0.3], defaults: testDefaults, isOnline: { true }), r) }
    func stage(_ ids: String, folder: Character = "F", slow: Bool = true) {
        FakeDrive.reset(); data = [:]
        for c in ids { data[ID(c)] = randomData(size); FakeDrive.files[ID(c)] = .init(name: "\(c).mp4", data: data[ID(c)]!, slow: slow) }
        page(ids, folder)
    }
    func page(_ ids: String, _ folder: Character = "F") { FakeDrive.lock.withLock { FakeDrive.pages[ID(folder)] = "<title>Trip</title>" + ids.map { entry(fileLink(ID($0)), "\($0).mp4") }.joined() } }
    func full(_ id: Character) -> [String?] { FakeDrive.lock.withLock { FakeDrive.log.filter { $0.id == ID(id) && $0.range != "bytes=0-0" }.map(\.range) } }
    func good(_ dir: URL, _ ids: String) -> Bool { ids.allSatisfy { (try? Data(contentsOf: dir.appendingPathComponent("Trip/\($0).mp4"))) == data[ID($0)] } }
    let link = folderLink(ID("F"))

    print("continue after Stop and reopening")
    stage("ABCDEG"); testDefaults.set(2, forKey: "filesAtOnce")
    var dir = tempDir(), (e, recents) = open()
    e.start(link: link, destination: dir)
    _ = await wait { e.savedCount == 2 && e.items[2].received > 600_000 }
    let part = { tree(dir).filter { $0.hasSuffix(RecentDownload.partSuffix) } }
    e.stop(); _ = await wait { !e.isRunning }
    let time1 = e.elapsed
    check(part().count == 2 && part().allSatisfy { $0.hasPrefix("Trip/.") }, "unfinished files are kept, hidden")
    (e, recents) = open()
    var r = recents.match("https://drive.google.com/drive/u/0/folders/\(ID("F"))?usp=sharing")
    check(r?.state == .unfinished && r?.files.count == 2 && r?.total == 6 && r?.destination == dir.path && r?.limit == 2, "link, folder, progress and booster are remembered")
    let kept = e
    FakeDrive.lock.withLock { FakeDrive.log = [] }
    kept.start(link: link, destination: dir, continuing: r)
    _ = await wait { !kept.isRunning }
    check(good(dir, "ABCDEG") && kept.failedIndices.isEmpty && tree(dir).count == 7, "all 6 files identical in the same folder, no leftovers")
    check(full("A").isEmpty && full("B").isEmpty, "saved files were not downloaded again")
    check(full("C").count == 1 && full("C")[0]?.hasPrefix("bytes=") == true, "a part-finished file continued: \(full("C").compactMap { $0 })")
    check(kept.elapsed > time1 && kept.elapsed < time1 + 60, "time adds up: \(formatTime(time1)) then \(formatTime(kept.elapsed))")
    (e, recents) = open(); r = recents.items.first
    check(recents.items.count == 1 && r?.state == .finished, "now listed as finished, once")

    print("check for new files")
    data[ID("H")] = randomData(size)
    FakeDrive.lock.withLock { FakeDrive.files[ID("H")] = .init(name: "H.mp4", data: data[ID("H")]!) }
    FakeDrive.lock.withLock { FakeDrive.log = [] }
    e.start(link: link, destination: dir, continuing: r); _ = await wait { !e.isRunning }
    check(e.headline == "Already up to date" && "ABCDEG".allSatisfy { full($0).isEmpty }, "nothing new: nothing downloaded")
    page("ABCDEGH"); data[ID("A")] = randomData(size + 5)
    FakeDrive.lock.withLock { FakeDrive.files[ID("A")] = .init(name: "A.mp4", data: data[ID("A")]!, modified: "Thu, 10 Dec 2026 00:00:00 GMT") }
    e.start(link: link, destination: dir, continuing: recents.items.first); _ = await wait { !e.isRunning }
    check((try? Data(contentsOf: dir.appendingPathComponent("Trip/H.mp4"))) == data[ID("H")], "a new file is added")
    check((try? Data(contentsOf: dir.appendingPathComponent("Trip/A (1).mp4"))) == data[ID("A")] && tree(dir).contains("Trip/A.mp4"), "a changed file is added beside the old one")

    print("files changed on this Mac")
    let mine = Data("my own edit".utf8), b = dir.appendingPathComponent("Trip/B.mp4")
    try! mine.write(to: b); try! FileManager.default.removeItem(at: dir.appendingPathComponent("Trip/C.mp4"))
    e.start(link: link, destination: dir, continuing: recents.items.first); _ = await wait { !e.isRunning }
    check((try? Data(contentsOf: b)) == mine && (try? Data(contentsOf: dir.appendingPathComponent("Trip/B (1).mp4"))) == data[ID("B")], "an edited file is never touched; a fresh copy goes beside it")
    check((try? Data(contentsOf: dir.appendingPathComponent("Trip/C.mp4"))) == data[ID("C")], "a deleted file comes back")
    try! FileManager.default.moveItem(at: dir.appendingPathComponent("Trip"), to: dir.appendingPathComponent("Moved"))
    check(recents.items.first?.state == .missing, "a moved folder is noticed")

    print("sudden crash")
    stage("ABCD"); dir = tempDir(); testDefaults.set(2, forKey: "filesAtOnce"); (e, recents) = open()
    e.start(link: link, destination: dir)
    _ = await wait { e.items.count == 4 && e.items[0].received > 600_000 && recents.items.first?.parts.count == 2 && recents.items.first?.parts[0].modified != nil }
    let frozen = try! Data(contentsOf: file), copy = tempDir().appendingPathComponent("Trip")
    e.pause(); try? await Task.sleep(nanoseconds: 200_000_000)
    try! FileManager.default.copyItem(at: dir.appendingPathComponent("Trip"), to: copy)
    e.stop(); _ = await wait { !e.isRunning }
    // Put back what was on disk at that moment, as if SwiftD had never had the chance to tidy up.
    try! FileManager.default.removeItem(at: dir.appendingPathComponent("Trip")); try! FileManager.default.moveItem(at: copy, to: dir.appendingPathComponent("Trip")); try! frozen.write(to: file)
    (e, recents) = open(); FakeDrive.lock.withLock { FakeDrive.log = [] }
    e.start(link: link, destination: dir, continuing: recents.items.first); _ = await wait { !e.isRunning }
    check(good(dir, "ABCD") && !tree(dir).contains { $0.hasSuffix(RecentDownload.partSuffix) }, "continues after a crash, all files identical")
    check(full("A").compactMap { $0 }.count == 1, "and from the middle of a file")

    print("damaged part, and a change on Drive meanwhile")
    stage("AB"); dir = tempDir(); (e, recents) = open(); e.start(link: link, destination: dir)
    _ = await wait { e.items.count == 2 && e.items.allSatisfy { $0.received > 600_000 } }
    e.stop(); _ = await wait { !e.isRunning }
    let p = dir.appendingPathComponent("Trip/.A.mp4" + RecentDownload.partSuffix), h = try! FileHandle(forWritingTo: p); try! h.write(contentsOf: Data(count: 5000)); try! h.close()
    data[ID("B")] = randomData(size)
    FakeDrive.lock.withLock { FakeDrive.files[ID("B")] = .init(name: "B.mp4", data: data[ID("B")]!, modified: "Fri, 11 Dec 2026 00:00:00 GMT") }
    e.start(link: link, destination: dir, continuing: recents.items.first); _ = await wait { !e.isRunning }
    check(good(dir, "AB") && e.failedIndices.isEmpty, "both end up right: the damage is caught and the new version is whole")

    print("blocked file keeps its part")
    stage("AB"); dir = tempDir(); (e, recents) = open(); e.start(link: link, destination: dir)
    _ = await wait { e.items.count == 2 && e.items.allSatisfy { $0.received > 600_000 } }
    e.pause(); FakeDrive.lock.withLock { FakeDrive.files[ID("A")]!.quota = true }; e.resume(); _ = await wait { !e.isRunning }
    check(e.failedIndices == [0] && recents.items.first?.parts.count == 1 && recents.items.first?.state == .unfinished, "blocked halfway: the part is kept for later")
    FakeDrive.lock.withLock { FakeDrive.files[ID("A")]!.quota = false; FakeDrive.log = [] }
    e.retryFailed(); _ = await wait { !e.isRunning }
    check(good(dir, "AB") && full("A").first??.hasPrefix("bytes=") == true, "Retry continues it")

    print("recent list")
    dir = tempDir()
    for c in "WXYZ" { stage("A", folder: c, slow: false); (e, recents) = open(); e.start(link: folderLink(ID(c)), destination: dir); _ = await wait { !e.isRunning } }
    check(recents.items.map(\.driveID) == [ID("Z"), ID("Y"), ID("X")], "keeps the last 3, newest first")
    stage("AB", folder: "X"); e.start(link: folderLink(ID("X")), destination: dir); _ = await wait { e.items.count == 2 && e.items[0].received > 600_000 }; e.stop(); _ = await wait { !e.isRunning }
    check(recents.items.count == 3 && recents.items[0].driveID == ID("X") && recents.items[0].state == .unfinished, "starting over replaces the old entry")
    let other = dir.appendingPathComponent("Trip/.mine"); try? Data("x".utf8).write(to: other)
    recents.clear()
    check(recents.items.isEmpty && !tree(dir).contains { $0.hasSuffix(RecentDownload.partSuffix) } && FileManager.default.fileExists(atPath: other.path), "Clear removes the list and SwiftD's unfinished files only")
    let mode = (try! FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as! NSNumber).intValue
    check(mode == 0o600, "only this Mac account can read the list")
    try! Data("broken".utf8).write(to: file); check(Recents(file: file).items.isEmpty, "a damaged list is ignored")

    print("single file")
    stage("A"); (e, recents) = open(); dir = tempDir(); e.start(link: fileLink(ID("A")), destination: dir)
    _ = await wait { (e.items.first?.received ?? 0) > 600_000 }; e.stop(); _ = await wait { !e.isRunning }
    (e, recents) = open(); e.start(link: fileLink(ID("A")), destination: dir, continuing: recents.items.first); _ = await wait { !e.isRunning }
    check(tree(dir) == ["A.mp4"] && (try? Data(contentsOf: dir.appendingPathComponent("A.mp4"))) == data[ID("A")] && recents.items.first?.title == "A.mp4", "a single file continues too")
    check(formatTime(84) == "1:24" && formatTime(3849) == "1:04:09", "clock format")
    testDefaults.removeObject(forKey: "filesAtOnce")
}
