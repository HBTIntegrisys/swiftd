import Foundation
import Combine

enum FileStatus: Equatable {
    case waiting, downloading, paused, downloaded, checking, verified
    /// A Google Doc, Sheet, Slides or Drawing: exported on request, so Drive has no size to compare.
    case exported
    case failed(String)

    var isFailed: Bool { if case .failed = self { return true } else { return false } }
    var isSaved: Bool { [.downloaded, .checking, .verified, .exported].contains(self) }
}

struct FileItem: Identifiable {
    let id = UUID()
    var name: String
    var ref: DriveRef
    var path: [String]
    var size: Int64?
    var crc32c: String?
    var modified: String?
    var received: Int64 = 0
    var status: FileStatus = .waiting
    var canRetry = true
    var saved: URL?
}

enum StepState { case notStarted, active, done, failed }

struct Step {
    var title: String
    var state: StepState = .notStarted
    var detail = ""
}

@MainActor
final class Engine: ObservableObject {
    enum Phase { case idle, running, stopped, finished, couldNotStart }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var isPaused = false
    @Published private(set) var isStopping = false
    @Published private(set) var items: [FileItem] = []
    @Published private(set) var steps = Engine.freshSteps
    @Published private(set) var current: Int?
    @Published private(set) var headline = "Ready"
    @Published private(set) var subline = "Paste a Drive link to begin."
    @Published private(set) var fraction: Double?
    @Published private(set) var errorText: String?
    @Published private(set) var resultURL: URL?

    private static let freshSteps = ["Find files", "Check space", "Download", "Verify"].map { Step(title: $0) }
    private let client: DriveClient
    private let usesScrolling: Bool
    private var job: Task<Void, Never>?
    private var transfer: Task<Void, Error>?
    private var awake: NSObjectProtocol?
    private var destination = URL(fileURLWithPath: "/")
    private var root: URL?
    private var rootName: String?
    private var folders: [[String]] = []
    private var seen: Set<String> = []
    private var scrollConfirmed = true
    private var beforePause = ""
    private var speeds: [(time: TimeInterval, bytes: Int64)] = []

    init(client: DriveClient = DriveClient(), usesScrolling: Bool = true) {
        self.client = client
        self.usesScrolling = usesScrolling
    }

    var isRunning: Bool { phase == .running }
    var failedIndices: [Int] { items.indices.filter { items[$0].status.isFailed } }
    var retryableCount: Int { items.filter { $0.status.isFailed && $0.canRetry }.count }
    var savedCount: Int { items.filter { $0.status.isSaved }.count }

    // MARK: Controls

    func start(link: String, destination: URL) {
        guard !isRunning else { return }
        reset()
        self.destination = destination
        launch { [self] in
            begin(0, "Reading the link")
            let ref = try await retrying { try await self.client.resolve(try parseLink(link)) }
            if ref.kind == .folder { try await walk(ref, path: [], title: nil) }
            else { items.append(FileItem(name: "File", ref: ref, path: [])) }
            finishFinding()
            try await measure()
            try await download()
            try await verify()
        }
    }

    func retryFailed() {
        guard !isRunning, retryableCount > 0 else { return }
        launch { [self] in
            errorText = nil
            for i in 2...3 { steps[i] = Step(title: steps[i].title) }
            let lostFolders = items.filter { $0.status.isFailed && $0.canRetry && $0.ref.kind == .folder }
            items.removeAll { i in lostFolders.contains { $0.id == i.id } }
            for i in items.indices where items[i].status.isFailed && items[i].canRetry {
                // A file that failed its check was saved by this app and is known to be bad.
                if let bad = items[i].saved { try? FileManager.default.removeItem(at: bad) }
                items[i].saved = nil
                items[i].received = 0
                items[i].size = nil
                items[i].status = .waiting
            }
            if !lostFolders.isEmpty {
                begin(0, "Reading folders again")
                for f in lostFolders { seen.remove(f.ref.id); try await walk(f.ref, path: f.path, title: f.name) }
                finishFinding()
            }
            try await measure()
            try await download()
            try await verify()
        }
    }

    func pause() {
        guard isRunning, !isPaused, !isStopping else { return }
        isPaused = true
        if let c = current, items[c].status == .downloading { items[c].status = .paused }
        transfer?.cancel()
        beforePause = subline
        subline = "Paused. Resume carries on from here."
        keepAwake(false)
    }

    func resume() {
        guard isRunning, isPaused else { return }
        isPaused = false
        speeds = []
        if let c = current, items[c].status == .paused { items[c].status = .downloading }
        subline = steps[2].state == .active ? "Resuming…" : beforePause
        keepAwake(true)
    }

    func stop() {
        guard isRunning, !isStopping else { return }
        isStopping = true
        isPaused = false
        job?.cancel()
        transfer?.cancel()
    }

    func stopAndWait() async {
        stop()
        await job?.value
    }

    func clear() {
        guard !isRunning else { return }
        reset()
    }

    // MARK: Running

    private func reset() {
        phase = .idle
        items = []; steps = Engine.freshSteps; current = nil; fraction = nil; errorText = nil; resultURL = nil
        headline = "Ready"; subline = "Paste a Drive link to begin."
        root = nil; rootName = nil; folders = []; seen = []; scrollConfirmed = true; speeds = []
    }

    private func launch(_ work: @escaping () async throws -> Void) {
        phase = .running
        isPaused = false
        isStopping = false
        keepAwake(true)
        job = Task {
            do {
                try await work()
                conclude()
            } catch {
                current = nil
                let active = steps.firstIndex { $0.state == .active }
                if isStopping || error is CancellationError {
                    phase = .stopped
                    if let a = active { steps[a].state = .notStarted; steps[a].detail = "Stopped" }
                    for i in items.indices where [.downloading, .paused].contains(items[i].status) { items[i].status = .waiting; items[i].received = 0 }
                    for i in items.indices where items[i].status == .checking { items[i].status = .downloaded }
                    headline = "Stopped"
                    subline = savedCount == 0 ? "No files were saved." : "\(count(savedCount)) saved. The rest were not downloaded."
                } else {
                    phase = .couldNotStart
                    let text = error.localizedDescription
                    if let a = active { steps[a].state = .failed; steps[a].detail = "Couldn't finish" }
                    errorText = text
                    headline = "Download didn't finish"
                    subline = text
                }
            }
            isPaused = false
            isStopping = false
            keepAwake(false)
        }
    }

    private func conclude() {
        phase = .finished
        current = failedIndices.first
        let bytes = items.filter { $0.status.isSaved }.reduce(Int64(0)) { $0 + $1.received }
        let bad = failedIndices.count
        if items.isEmpty {
            headline = "This folder is empty"
            subline = "There was nothing to download."
            fraction = nil
        } else if bad == 0 {
            headline = "Download complete"
            subline = "\(count(items.count)), \(formatBytes(bytes)), none failed"
            fraction = 1
        } else {
            headline = "\(count(bad)) failed"
            subline = "\(savedCount) of \(items.count) saved, \(formatBytes(bytes)). " + (retryableCount > 0 ? "Retry downloads only what failed." : "See the list for the reason.")
            fraction = Double(savedCount) / Double(items.count)
        }
    }

    private func count(_ n: Int) -> String { n == 1 ? "1 file" : "\(n) files" }

    private func begin(_ i: Int, _ detail: String) {
        steps[i].state = .active
        steps[i].detail = detail
        headline = ["Finding files", "Checking space", "Downloading", "Comparing with Drive"][i]
        subline = ["The total appears once the end is reached.", "Reading every file's size from Drive.", "Starting…", "Checking the file count, sizes and contents."][i]
        fraction = i == 0 ? nil : 0
    }

    /// Waits here while paused; throws once stopped.
    private func checkpoint() async throws {
        while isPaused { try await Task.sleep(nanoseconds: 100_000_000) }
        try Task.checkCancellation()
    }

    private func retrying<T>(_ work: () async throws -> T) async throws -> T {
        var tries = 0
        while true {
            try await checkpoint()
            do { return try await work() } catch let e as DriveError where e.isTemporary && tries < 3 {
                tries += 1
                try await Task.sleep(nanoseconds: UInt64(tries) * 1_500_000_000)
            }
        }
    }

    private func keepAwake(_ on: Bool) {
        if on, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Downloading from Google Drive")
        } else if !on, let a = awake {
            ProcessInfo.processInfo.endActivity(a)
            awake = nil
        }
    }

    // MARK: 1. Find files

    private func walk(_ ref: DriveRef, path: [String], title: String?) async throws {
        guard seen.insert(ref.id).inserted else { return }
        let isRoot = path.isEmpty
        var listing: (title: String, items: [ListedItem])?
        var listError: Error?
        do { listing = try await retrying { try await self.client.listFolder(ref) } }
        catch is CancellationError { throw CancellationError() }
        catch { listError = error }
        if isRoot { rootName = safeName(listing?.title.isEmpty == false ? listing!.title : "Google Drive folder") }

        var refs: [(name: String, ref: DriveRef?)] = (listing?.items ?? []).map { ($0.name, try? parseLink($0.link)) }
        // Drive's page shows about 50 items at a time, so scroll it to the end to prove nothing is missing.
        if usesScrolling, (listError as? DriveError) != .noAccess, isRoot || listing == nil || refs.count >= 50 {
            let base = items.count
            steps[0].detail = "Scrolling to the end of the folder"
            let outcome = try await FolderScroller().scroll(ref, expected: listing.map { $0.items.count }, checkpoint: checkpoint) { n in
                self.steps[0].detail = "Scrolling, \(base + n) found so far"
            }
            if case .reachedEnd(let found) = outcome, listing != nil || !found.isEmpty {
                let onPage = Set(found.map(\.id)), listed = Set(refs.compactMap { $0.ref?.id })
                // A shortcut has its own ID on the page but its target's in the list, so match those by name.
                var unmatched = refs.filter { r in r.ref.map { !onPage.contains($0.id) } ?? true }.map(\.name)
                for f in found where !listed.contains(f.id) {
                    if let same = unmatched.firstIndex(of: f.name) { unmatched.remove(at: same); continue }
                    refs.append((f.name, DriveRef(kind: .unknown, id: f.id, key: nil)))
                }
                if !unmatched.isEmpty { scrollConfirmed = false }
                listError = nil
            } else {
                scrollConfirmed = false
            }
        }
        if let e = listError {
            if isRoot { throw e }
            items.append(FileItem(name: title ?? "Folder", ref: ref, path: path, status: .failed(e.localizedDescription)))
            return
        }
        if !folders.contains(path) { folders.append(path) }

        var subfolders: [(String, DriveRef)] = []
        for (name, found) in refs {
            guard let found = found else {
                items.append(FileItem(name: name, ref: ref, path: path, status: .failed(DriveError.unsupported.localizedDescription), canRetry: false))
                continue
            }
            do {
                let real = try await retrying { try await self.client.resolve(found) }
                if real.kind == .folder { subfolders.append((name, real)) }
                else { items.append(FileItem(name: name, ref: real, path: path)) }
            } catch is CancellationError { throw CancellationError() }
            catch { items.append(FileItem(name: name, ref: found, path: path, status: .failed(error.localizedDescription))) }
            steps[0].detail = "\(items.count) found so far"
        }
        for (name, sub) in subfolders {
            var unique = safeName(name), n = 1
            while folders.contains(where: { $0.map { $0.lowercased() } == (path + [unique]).map { $0.lowercased() } }) {
                unique = "\(safeName(name)) (\(n))"; n += 1
            }
            try await walk(sub, path: path + [unique], title: name)
        }
    }

    private func finishFinding() {
        steps[0].state = .done
        let isFolder = rootName != nil
        let end = !isFolder || !usesScrolling ? "" : scrollConfirmed ? ", end of folder reached" : ", but scrolling couldn't confirm the count"
        steps[0].detail = "\(count(items.count)) found" + end
    }

    // MARK: 2. Check space

    private func measure() async throws {
        begin(1, "Reading file sizes")
        let todo = items.indices.filter { items[$0].status == .waiting && items[$0].ref.kind.exportFormat == nil }
        var done = 0, next = 0
        try await withThrowingTaskGroup(of: (Int, Result<RemoteInfo, Error>).self) { @MainActor group in
            @MainActor func add() async throws {
                guard next < todo.count else { return }
                let i = todo[next], ref = items[i].ref
                next += 1
                try await checkpoint()
                group.addTask {
                    do { return (i, .success(try await self.retrying { try await self.client.info(ref) })) }
                    catch is CancellationError { throw CancellationError() }
                    catch { return (i, .failure(error)) }
                }
            }
            for _ in 0..<4 { try await add() }
            while let (i, result) = try await group.next() {
                switch result {
                case .success(let info):
                    if let n = info.name { items[i].name = n }
                    items[i].size = info.size
                    items[i].crc32c = info.crc32c
                    items[i].modified = info.modified
                case .failure(let e):
                    items[i].status = .failed(e.localizedDescription)
                    items[i].canRetry = (e as? DriveError) != .notDownloadable
                }
                done += 1
                steps[1].detail = "Size \(done) of \(todo.count)"
                fraction = Double(done) / Double(todo.count)
                try await add()
            }
        }
        let need = items.filter { $0.status == .waiting }.reduce(Int64(0)) { $0 + ($1.size ?? 0) }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let values = try? destination.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // External and network disks report 0 for the first figure.
        let free = max(values?.volumeAvailableCapacityForImportantUsage ?? 0, Int64(values?.volumeAvailableCapacity ?? 0))
        if free > 0, need + 50 << 20 > free { throw DriveError.tooBig(need: need, free: free) }
        steps[1].state = .done
        steps[1].detail = (need == 0 && todo.isEmpty ? "Google sets the size on export" : "\(formatBytes(need)) needed") + (free > 0 ? ", \(formatBytes(free)) free" : "")
    }

    // MARK: 3. Download

    private func download() async throws {
        let todo = items.indices.filter { items[$0].status == .waiting }
        begin(2, "")
        speeds = []
        if !items.isEmpty { try prepareFolders() }
        let expected = todo.reduce(Int64(0)) { $0 + (items[$1].size ?? 0) }
        var before: Int64 = 0
        for (n, i) in todo.enumerated() {
            try await checkpoint()
            current = i
            items[i].status = .downloading
            let ticker = Task { @MainActor [weak self, before] in
                while !Task.isCancelled {
                    self?.report(i, n: n, of: todo.count, before: before, expected: expected)
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
            }
            defer { ticker.cancel() }
            do {
                try await fetch(i)
                items[i].status = .downloaded
            } catch {
                if isStopping || error is CancellationError { throw CancellationError() }
                items[i].received = 0
                items[i].status = .failed(error.localizedDescription)
                // A full disk or missing folder will fail every other file too.
                if case .disk = error as? DriveError, !FileManager.default.isWritableFile(atPath: destination.path) { throw error }
            }
            before += items[i].received
        }
        current = nil
        let bad = failedIndices.count
        steps[2].state = bad == 0 ? .done : .failed
        steps[2].detail = "\(count(savedCount)) saved" + (bad == 0 ? "" : ", \(bad) failed")
    }

    private func prepareFolders() throws {
        do {
            if root == nil {
                root = rootName.map { freeURL(destination.appendingPathComponent($0), isFolder: true) } ?? destination
                if rootName != nil { resultURL = root }
            }
            for f in folders where rootName != nil {
                try FileManager.default.createDirectory(at: f.reduce(root!) { $0.appendingPathComponent($1) }, withIntermediateDirectories: true)
            }
        } catch { throw DriveError.disk(error.localizedDescription) }
    }

    private var sink: Sink?

    private func report(_ i: Int, n: Int, of total: Int, before: Int64, expected: Int64) {
        guard let s = sink, items.indices.contains(i), [.downloading, .paused].contains(items[i].status) else { return }
        let got = s.count
        if items[i].received != got { items[i].received = got }
        let done = before + got
        fraction = expected > 0 ? min(1, Double(done) / Double(expected)) : Double(n) / Double(total)
        let title = expected > 0 ? "\(formatBytes(done)) of \(formatBytes(expected))" : "\(formatBytes(done)) so far"
        let detail = (isPaused ? "Paused at file " : "File ") + "\(n + 1) of \(total)"
        if steps[2].detail != detail { steps[2].detail = detail }
        if headline != title { headline = title }
        guard !isPaused else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let last = speeds.last, done < last.bytes { speeds = [] }
        speeds.append((now, done))
        speeds.removeAll { now - $0.time > 8 }
        guard let first = speeds.first, now - first.time > 1 else { return }
        let rate = Double(done - first.bytes) / (now - first.time)
        if rate < 1 { subline = "Waiting for Google Drive…" }
        else if expected > 0 { subline = "\(formatBytes(Int64(rate)))/s, \(timeLeft(Double(expected - done) / rate))" }
        else { subline = "\(formatBytes(Int64(rate)))/s" }
    }

    private func timeLeft(_ s: Double) -> String {
        if s < 60 { return "less than a minute left" }
        let m = Int((s / 60).rounded())
        return m < 60 ? "about \(m) min left" : "about \(m / 60) h \(m % 60) min left"
    }

    /// Downloads one file, continuing from the last byte after a pause or a dropped connection.
    private func fetch(_ i: Int) async throws {
        let item = items[i]
        let folder = rootName == nil ? root! : item.path.reduce(root!) { $0.appendingPathComponent($1) }
        var name = safeName(item.name)
        if let ext = item.ref.kind.exportFormat, !name.lowercased().hasSuffix("." + ext) { name += "." + ext }
        let part = freeURL(folder.appendingPathComponent(name + ".part"))
        guard FileManager.default.createFile(atPath: part.path, contents: nil), let handle = try? FileHandle(forWritingTo: part)
        else { throw DriveError.disk("can't write to \(folder.lastPathComponent)") }
        let sink = Sink(handle, expected: item.size)
        self.sink = sink
        var kept = false
        defer {
            self.sink = nil
            transfer = nil
            try? handle.close()
            if !kept { try? FileManager.default.removeItem(at: part) }
        }
        var tries = 0
        while true {
            try await checkpoint()
            items[i].status = .downloading
            if item.ref.kind.exportFormat != nil { try sink.restart(at: 0) }
            let offset = sink.count
            let client = self.client
            let t = Task.detached {
                try await client.content(item.ref, offset: offset, unchangedSince: sink.modified ?? item.modified,
                                         onStart: sink.begin, onData: sink.write)
            }
            transfer = t
            do {
                try await t.value
                if let want = sink.expected, sink.count != want { throw DriveError.interrupted }
                break
            } catch is CancellationError {
                if isStopping { throw CancellationError() }
                // Paused: the part-finished file stays, and the loop waits at the checkpoint.
                continue
            } catch let e as DriveError where e.isTemporary && tries < 5 {
                tries = sink.count > offset ? 1 : tries + 1
                if !isPaused { subline = "Connection lost. Trying again…" }
                try await Task.sleep(nanoseconds: UInt64(min(tries * 2, 10)) * 1_000_000_000)
            }
        }
        do {
            try handle.synchronize()
            // A single Google Doc link carries no name until Google exports it.
            if rootName == nil, item.ref.kind.exportFormat != nil, let real = sink.name { name = safeName(real) }
            let final = freeURL(folder.appendingPathComponent(name))
            try FileManager.default.moveItem(at: part, to: final)
            kept = true
            items[i].saved = final
            items[i].name = final.lastPathComponent
            if rootName == nil { resultURL = final }
        } catch { throw DriveError.disk(error.localizedDescription) }
        items[i].received = sink.count
        items[i].size = sink.expected ?? sink.count
        if let c = sink.crc32c { items[i].crc32c = c } else if sink.replaced { items[i].crc32c = nil }
    }

    // MARK: 4. Verify

    private func verify() async throws {
        begin(3, "")
        let todo = items.indices.filter { items[$0].status == .downloaded }
        for (n, i) in todo.enumerated() {
            try await checkpoint()
            current = i
            items[i].status = .checking
            steps[3].detail = "File \(n + 1) of \(todo.count)"
            fraction = Double(n) / Double(todo.count)
            let item = items[i]
            guard let url = item.saved, let onDisk = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value else {
                items[i].status = .failed("Missing from the folder")
                continue
            }
            if item.ref.kind.exportFormat != nil {
                items[i].status = onDisk > 0 ? .exported : .failed("Google sent an empty file")
                continue
            }
            // Ask Drive again rather than trusting the earlier answer; fall back to it if Drive won't say.
            var truth = RemoteInfo(name: nil, size: item.size, crc32c: item.crc32c, modified: nil)
            do {
                let fresh = try await retrying { try await self.client.info(item.ref) }
                if fresh.size != nil { truth = fresh }
            } catch is CancellationError { throw CancellationError() } catch {}
            if truth.size != onDisk { items[i].status = .failed("Size differs from Drive"); continue }
            if let want = truth.crc32c {
                let got = try await Task.detached(priority: .userInitiated) { try Engine.checksum(url) }.value
                if got != want { items[i].status = .failed("Contents differ from Drive"); continue }
            }
            items[i].status = .verified
        }
        current = nil
        let matched = items.filter { $0.status == .verified }.count, exports = items.filter { $0.status == .exported }.count
        let bad = failedIndices.count
        steps[3].state = bad == 0 ? .done : .failed
        steps[2].state = bad == 0 ? .done : .failed
        var parts: [String] = []
        if items.count - exports > 0 { parts.append("\(matched) of \(items.count - exports) sizes match Drive") }
        if exports > 0 { parts.append("\(exports) exported by Google") }
        steps[3].detail = parts.isEmpty ? "Nothing to check" : parts.joined(separator: ", ")
    }

    nonisolated static func checksum(_ url: URL) throws -> String {
        do {
            let h = try FileHandle(forReadingFrom: url)
            defer { try? h.close() }
            var crc = CRC32C()
            while try autoreleasepool(invoking: {
                guard let d = try h.read(upToCount: 4 << 20), !d.isEmpty else { return false }
                crc.update(d)
                return true
            }) {}
            return crc.base64
        } catch { throw DriveError.disk(error.localizedDescription) }
    }
}

/// Writes one file as it arrives. Used from the network queue, read by the window.
private final class Sink: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle
    private var written: Int64 = 0
    private var want: Int64?
    private var stamp: String?
    private var title: String?
    private var sum: String?
    private var changed = false

    init(_ handle: FileHandle, expected: Int64?) { self.handle = handle; want = expected }

    var count: Int64 { lock.withLock { written } }
    var expected: Int64? { lock.withLock { want } }
    var modified: String? { lock.withLock { stamp } }
    var name: String? { lock.withLock { title } }
    var crc32c: String? { lock.withLock { sum } }
    var replaced: Bool { lock.withLock { changed } }

    func restart(at offset: Int64) throws {
        do { try handle.truncate(atOffset: UInt64(offset)); try handle.seek(toOffset: UInt64(offset)) }
        catch { throw DriveError.disk(error.localizedDescription) }
        lock.withLock { written = offset }
    }

    func begin(_ info: RemoteInfo, _ start: Int64) throws -> Bool {
        if start > 0, info.size != expected || start > count {
            // The file changed on Drive, so the first part no longer belongs to it.
            try restart(at: 0)
            lock.withLock { want = info.size; changed = true; stamp = nil }
            throw DriveError.interrupted
        }
        try restart(at: start)
        lock.withLock {
            if let s = info.size { if want != nil, want != s { changed = true }; want = s }
            if let m = info.modified { stamp = m }
            if let n = info.name { title = n }
            if let c = info.crc32c { sum = c }
        }
        return true
    }

    func write(_ d: Data) throws {
        do { try handle.write(contentsOf: d) } catch { throw DriveError.disk(error.localizedDescription) }
        lock.withLock { written += Int64(d.count) }
    }
}
