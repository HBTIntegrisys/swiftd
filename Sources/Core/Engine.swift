import Foundation
import Combine
import Network
import CryptoKit

enum FileStatus: Equatable {
    case waiting, downloading, paused, downloaded, checking, verified
    /// Failed for now; tried again after the other files, as retry 1 or 2.
    case willRetry(Int)
    /// Started, but making way for files higher up the list.
    case onHold
    /// Not reached before the download was stopped.
    case notDownloaded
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
    var retries = 0
    /// Saved, but it did not match Drive.
    var isBadCopy = false
    /// Saved by an earlier run, so it is never deleted, even if it no longer matches.
    var isEarlier = false
    /// Not shared publicly; signing in might be enough to get it.
    var needsSignIn = false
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
    /// Such as "About 2 min left", while that can be worked out.
    @Published private(set) var remaining: String?
    /// Working time in seconds, without pauses.
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var fraction: Double?
    @Published private(set) var errorText: String?
    @Published private(set) var resultURL: URL?
    /// The link itself couldn't be opened because it isn't shared with SwiftD's way in.
    @Published private(set) var linkNeedsAccess = false
    var needsSignInCount: Int { items.filter { $0.status.isFailed && $0.needsSignIn }.count }
    var isSignedIn: Bool { client.isSignedIn }

    /// What a failure says on its row, pointing to sign-in when that could help.
    private func reason(_ e: Error) -> (text: String, signIn: Bool) {
        switch e as? DriveError {
        case .noAccess? where !client.isSignedIn: return ("No access, sign in to download", true)
        case .noAccess?: return ("Your account can't open this", false)
        case .signedOut?: return (DriveError.signedOut.localizedDescription, true)
        default: return (e.localizedDescription, false)
        }
    }

    /// Gives the files that needed access another go, now that the account may open them.
    func retryNeedingSignIn() { retry(Set(items.filter { $0.status.isFailed && $0.needsSignIn }.map(\.id))) }

    private static let freshSteps = ["Find files", "Check space", "Download", "Verify"].map { Step(title: $0) }
    private let client: DriveClient
    private let usesScrolling: Bool
    private var job: Task<Void, Never>?
    private var awake: NSObjectProtocol?
    private var destination = URL(fileURLWithPath: "/")
    private var root: URL?
    private var rootName: String?
    private var folders: [[String]] = []
    private var seen: Set<String> = []
    private var scrollConfirmed = true
    private var beforePause = ""
    private var speeds: [(time: TimeInterval, bytes: Int64)] = []

    static let mostRetries = 2
    private let log: AppLog
    private let retryDelays: [Double]
    private let isOnline: () -> Bool
    private var todo: [Int] = []
    private var partials: [UUID: Sink] = [:]

    /// How many files download together. Changes only while nothing is moving.
    static let limits = 1...8
    @Published private(set) var limit: Int
    private let defaults: UserDefaults
    private let recents: Recents?
    private var link = ""
    private var record: RecentDownload?
    private var isContinuing = false
    private var canRemember = false
    private var newlySaved = 0
    private var clockStart: TimeInterval?
    private var clockBase: Double = 0
    private var lastRemembered: TimeInterval = 0
    private var workers: [Int: Task<Void, Never>] = [:]
    private var transfers: [Int: Task<Void, Error>] = [:]
    private var fatal: Error?
    private var offline = false
    private let busyDelays: [Double]
    private var throttled: Int?
    private var busyUntil = Date.distantPast
    private var busyLevel = 0
    private var strikes: [UUID: Int] = [:]

    init(client: DriveClient = DriveClient(), usesScrolling: Bool = true, log: AppLog? = nil, recents: Recents? = nil,
         retryDelays: [Double] = [5, 15], busyDelays: [Double] = [10, 20, 40, 60],
         defaults: UserDefaults = .standard, isOnline: @escaping () -> Bool = Connection.shared.isOnline) {
        self.client = client
        self.usesScrolling = usesScrolling
        self.log = log ?? .shared
        self.recents = recents
        self.retryDelays = retryDelays
        self.busyDelays = busyDelays
        self.defaults = defaults
        let saved = defaults.integer(forKey: "filesAtOnce")
        limit = Engine.limits.contains(saved) ? saved : 4
        self.isOnline = isOnline
    }

    var isRunning: Bool { phase == .running }
    var failedIndices: [Int] { items.indices.filter { items[$0].status.isFailed } }
    var retryableCount: Int { items.filter { $0.status.isFailed && $0.canRetry }.count }
    var waitingForRetry: Int { items.filter { if case .willRetry = $0.status { return true } else { return false } }.count }
    /// One file can be retried once the run is over, or joined to the queue while files are still downloading.
    func isActive(_ i: Int) -> Bool { (workers[i] != nil || i == current) && items[i].status != .onHold }
    var canChangeLimit: Bool { !isRunning || (isPaused && !isStopping) }

    func setLimit(_ n: Int) {
        let n = min(max(n, Engine.limits.lowerBound), Engine.limits.upperBound)
        guard canChangeLimit, n != limit else { return }
        limit = n
        defaults.set(n, forKey: "filesAtOnce")
        throttled = nil
        if isRunning { arrange() }
    }

    /// While paused, shows which started files go first on resuming and which wait on hold.
    private func arrange() {
        guard steps[2].state == .active else { return }
        let open = todo.filter { [.waiting, .downloading, .paused, .onHold].contains(items[$0].status) }.sorted()
        for (rank, i) in open.enumerated() {
            let started = workers[i] != nil || items[i].received > 0
            items[i].status = !started ? .waiting : rank < limit ? .paused : .onHold
        }
        current = open.prefix(limit).first { workers[$0] != nil } ?? current
    }

    func canRetryNow(_ item: FileItem) -> Bool {
        guard item.status.isFailed, item.canRetry, !isStopping else { return false }
        return !isRunning || (steps[2].state == .active && item.ref.kind != .folder)
    }
    var savedCount: Int { items.filter { $0.status.isSaved }.count }

    // MARK: Controls

    /// `continuing` picks up an earlier download: what it saved stays, and only the rest is fetched.
    func start(link: String, destination: URL, continuing earlier: RecentDownload? = nil) {
        guard !isRunning else { return }
        reset()
        self.destination = destination
        self.link = link
        if let earlier = earlier {
            isContinuing = true
            record = earlier
            clockBase = earlier.elapsed
            elapsed = earlier.elapsed
        }
        launch { [self] in
            begin(0, "Reading the link")
            let given = try parseLink(link)
            log.info("\(isContinuing ? "Continuing" : "Download started"), link \(shortLink(given)), saving to \(shortPath(destination))")
            let ref = try await retrying { try await self.client.resolve(given) }
            if ref.kind == .folder { try await walk(ref, path: [], title: nil) }
            else { items.append(FileItem(name: "File", ref: ref, path: [])) }
            finishFinding()
            reconcile(ref)
            try await measure()
            try await downloadAndVerify()
        }
    }

    func retryFailed() { retry(Set(items.filter { $0.status.isFailed && $0.canRetry }.map(\.id))) }

    func retry(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }), canRetryNow(items[i]) else { return }
        guard isRunning else { return retry([id]) }
        log.info("\(items[i].name) added back to the queue by hand")
        makeReady(i)
        items[i].retries = 0
        if !todo.contains(i) { todo.append(i) }
    }

    /// Clears a failed file so that it can be downloaded again.
    private func makeReady(_ i: Int) {
        // This copy was saved by SwiftD and is known to be bad.
        if let bad = items[i].saved, !items[i].isEarlier { try? FileManager.default.removeItem(at: bad) }
        items[i].isEarlier = false
        items[i].needsSignIn = false
        items[i].saved = nil
        items[i].isBadCopy = false
        items[i].received = partials[items[i].id]?.count ?? 0
        items[i].size = nil
        items[i].status = .waiting
    }

    private func retry(_ ids: Set<UUID>) {
        let chosen = items.filter { ids.contains($0.id) && $0.status.isFailed && $0.canRetry }
        guard !isRunning, !chosen.isEmpty else { return }
        launch { [self] in
            errorText = nil
            log.info("Retrying \(chosen.count == 1 ? chosen[0].name : count(chosen.count)) by hand")
            for i in 2...3 { steps[i] = Step(title: steps[i].title) }
            let lostFolders = chosen.filter { $0.ref.kind == .folder }
            items.removeAll { i in lostFolders.contains { $0.id == i.id } }
            for i in items.indices where ids.contains(items[i].id) {
                makeReady(i)
                items[i].retries = 0
            }
            if !lostFolders.isEmpty {
                begin(0, "Reading folders again")
                for f in lostFolders { seen.remove(f.ref.id); try await walk(f.ref, path: f.path, title: f.name) }
                finishFinding()
            }
            try await measure()
            try await downloadAndVerify()
        }
    }

    func pause() {
        guard isRunning, !isPaused, !isStopping else { return }
        isPaused = true
        for i in workers.keys where items[i].status == .downloading { items[i].status = .paused }
        transfers.values.forEach { $0.cancel() }
        log.info("Paused")
        stopClock()
        remaining = nil
        beforePause = subline
        subline = "Paused. Resume carries on from here."
        keepAwake(false)
    }

    func resume() {
        guard isRunning, isPaused else { return }
        isPaused = false
        startClock()
        log.info("Resumed, \(limit) \(limit == 1 ? "file" : "files") at once")
        speeds = []
        arrange()
        for (i, w) in workers {
            if items[i].status == .onHold { w.cancel() } else if items[i].status == .paused { items[i].status = .downloading }
        }
        subline = steps[2].state == .active ? "Resuming…" : beforePause
        keepAwake(true)
    }

    func stop() {
        guard isRunning, !isStopping else { return }
        isStopping = true
        isPaused = false
        job?.cancel()
        workers.values.forEach { $0.cancel() }
        transfers.values.forEach { $0.cancel() }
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
        partials = [:]; record = nil; isContinuing = false; canRemember = false; newlySaved = 0
        clockStart = nil; clockBase = 0; elapsed = 0; remaining = nil
        linkNeedsAccess = false
        items = []; steps = Engine.freshSteps; current = nil; fraction = nil; errorText = nil; resultURL = nil
        headline = "Ready"; subline = "Paste a Drive link to begin."
        throttled = nil; busyUntil = .distantPast; busyLevel = 0; strikes = [:]; offline = false
        root = nil; rootName = nil; folders = []; seen = []; scrollConfirmed = true; speeds = []
    }

    private func launch(_ work: @escaping () async throws -> Void) {
        phase = .running
        isPaused = false
        isStopping = false
        keepAwake(true)
        startClock()
        let clock = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        job = Task {
            defer { clock.cancel() }
            do {
                try await work()
                conclude()
            } catch {
                current = nil
                let active = steps.firstIndex { $0.state == .active }
                if isStopping || error is CancellationError {
                    phase = .stopped
                    if let a = active { steps[a].state = .notStarted; steps[a].detail = "Stopped" }
                    for i in items.indices where items[i].status == .checking { items[i].status = .downloaded }
                    showStopped()
                    log.info("Stopped. \(count(savedCount)) saved")
                } else {
                    phase = .couldNotStart
                    let text = error.localizedDescription
                    if let a = active { steps[a].state = .failed; steps[a].detail = "Couldn't finish" }
                    errorText = text
                    linkNeedsAccess = [.noAccess, .signedOut].contains(error as? DriveError)
                    headline = "Download didn't finish"
                    subline = text
                    log.error("Download didn't finish. \(text)")
                }
                for i in items.indices where !items[i].status.isSaved && !items[i].status.isFailed {
                    items[i].status = .notDownloaded
                    items[i].received = 0
                }
            }
            stopClock()
            remaining = nil
            // Unfinished parts stay for later if the download is remembered; otherwise there is no way back to them.
            if recents == nil || phase == .finished && failedIndices.isEmpty {
                for s in partials.values { s.discard() }
                partials = [:]
            }
            remember()
            isPaused = false
            isStopping = false
            keepAwake(false)
        }
    }

    private func showStopped() {
        headline = "Stopped"
        subline = savedCount == 0 ? "No files were saved." : "\(count(savedCount)) saved. " + (recents == nil ? "The rest were not downloaded." : "You can continue any time.")
    }

    private func conclude() {
        defer { if bad() == 0 { log.info("\(headline). \(subline). Took \(formatTime(elapsed))") } else { log.warning("\(headline). \(subline) Took \(formatTime(elapsed))") } }
        phase = .finished
        current = failedIndices.first
        let bytes = items.filter { $0.status.isSaved }.reduce(Int64(0)) { $0 + $1.received }
        let bad = bad()
        if items.contains(where: { $0.status == .notDownloaded }), bad == 0 {
            phase = .stopped
            showStopped()
            fraction = Double(savedCount) / Double(items.count)
        } else if items.isEmpty {
            headline = "This folder is empty"
            subline = "There was nothing to download."
            fraction = nil
        } else if bad == 0, isContinuing, newlySaved == 0 {
            headline = "Already up to date"
            subline = "\(count(items.count)), nothing new to download"
            fraction = 1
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

    // MARK: Time taken

    private func startClock() { clockStart = ProcessInfo.processInfo.systemUptime }

    private func stopClock() {
        guard let c = clockStart else { return }
        clockBase += ProcessInfo.processInfo.systemUptime - c
        clockStart = nil
        elapsed = clockBase
    }

    private func tick() {
        guard let c = clockStart else { return }
        elapsed = clockBase + ProcessInfo.processInfo.systemUptime - c
        // Often enough that little is lost if the Mac or the app stops suddenly.
        if steps[2].state == .active || steps[3].state == .active, ProcessInfo.processInfo.systemUptime - lastRemembered > 2 { remember() }
    }

    // MARK: Continuing later

    /// Matches what Drive has now with what an earlier run saved.
    private func reconcile(_ ref: DriveRef) {
        let files = FileManager.default
        func key(_ id: String, _ path: [String]) -> String { ([id] + path).joined(separator: "/") }
        if isContinuing, let old = record {
            let exists = files.fileExists(atPath: old.root)
            if exists { root = old.rootURL; if old.isFolder { resultURL = root } }
            let saved = Dictionary(old.files.map { (key($0.id, $0.path), $0) }, uniquingKeysWith: { a, _ in a })
            let parts = Dictionary(old.parts.map { (key($0.id, $0.path), $0) }, uniquingKeysWith: { a, _ in a })
            for i in items.indices where exists && items[i].status == .waiting {
                let k = key(items[i].ref.id, items[i].path)
                if let f = saved[k] {
                    let url = old.url(f.path, f.name)
                    let onDisk = (try? files.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
                    // A file that was changed or removed here is downloaded again; a changed one is left alone.
                    guard onDisk == f.size else { continue }
                    items[i].name = f.name
                    items[i].saved = url
                    items[i].isEarlier = true
                    items[i].size = f.size
                    items[i].received = f.size
                    items[i].crc32c = f.crc32c
                    items[i].modified = f.modified
                    items[i].status = items[i].ref.kind.exportFormat != nil ? .exported : f.checked ? .verified : .downloaded
                    if !old.isFolder { resultURL = url }
                } else if let p = parts[k], p.modified != nil {
                    let url = old.url(p.path, p.file)
                    guard let n = (try? files.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value, n > 0, n <= p.size ?? .max else { continue }
                    partials[items[i].id] = Sink(url, expected: p.size, count: n, modified: p.modified, crc32c: p.crc32c)
                    items[i].received = n
                }
            }
            log.info("\(count(savedCount)) already saved, \(partials.count) part-finished")
        } else {
            record = RecentDownload(link: link, driveID: (try? parseLink(link))?.id ?? ref.id, title: rootName ?? "", destination: destination.path,
                                    root: "", isFolder: rootName != nil, limit: limit, total: 0)
        }
        canRemember = true
    }

    /// Writes down where this download stands, so that it can be continued.
    private func remember() {
        lastRemembered = ProcessInfo.processInfo.systemUptime
        guard let recents = recents, canRemember, var r = record, let root = root, !items.isEmpty else { return }
        r.root = root.path
        r.limit = limit
        r.date = Date()
        r.elapsed = elapsed
        r.total = items.count
        if !r.isFolder { r.title = items[0].name }
        r.files = items.compactMap { i in
            guard i.status.isSaved, let u = i.saved else { return nil }
            return .init(id: i.ref.id, path: i.path, name: u.lastPathComponent, size: i.received, crc32c: i.crc32c, modified: i.modified,
                         checked: i.status == .verified || i.status == .exported)
        }
        r.parts = items.compactMap { i in
            partials[i.id].map { .init(id: i.ref.id, path: i.path, file: $0.url.lastPathComponent, size: $0.expected, crc32c: $0.crc32c, modified: $0.modified ?? i.modified) }
        }
        r.isFinished = phase == .finished && failedIndices.isEmpty
        record = r
        recents.save(r)
    }

    /// Shows how far an earlier download got, before it is continued.
    func show(_ r: RecentDownload) {
        guard !isRunning else { return }
        reset()
        headline = r.title
        elapsed = r.elapsed
        switch r.state {
        case .unfinished: fraction = Double(r.files.count) / Double(max(1, r.total)); subline = "Stopped with \(r.files.count) of \(r.total) saved"
        case .finished: fraction = 1; subline = "Finished"
        case .missing: fraction = 0; subline = "Nothing saved at the moment"
        }
    }

    private func bad() -> Int { failedIndices.count }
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
            do { return try await work() } catch let e as DriveError where e.isTemporary {
                if try await waitForConnection() { continue }
                guard tries < Engine.mostRetries else { throw e }
                tries += 1
                let wait = e.isBusy ? busyDelays[min(tries - 1, busyDelays.count - 1)] : min(Double(tries) * 1.5, retryDelays[0])
                if e.isBusy { log.warning("Google is busy, waiting \(Int(wait.rounded(.up))) s. \(e.reply)") }
                try await Task.sleep(nanoseconds: UInt64(wait * 1e9))
            }
        }
    }

    /// Being offline is not the file's fault, so wait for the connection instead of using up its retries.
    private func waitForConnection() async throws -> Bool {
        guard !isOnline() else { return false }
        if !offline { offline = true; log.warning("No internet connection. Waiting to continue") }
        while !isOnline() {
            try await checkpoint()
            subline = "No internet connection. Waiting to continue…"
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        if offline { offline = false; subline = "Connected again…"; log.info("Internet connection is back") }
        return true
    }

    private func keepAwake(_ on: Bool) {
        if on, awake == nil, defaults.object(forKey: "keepAwake") as? Bool ?? true {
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
        if usesScrolling, !client.isSignedIn, (listError as? DriveError) != .noAccess, isRoot || listing == nil || refs.count >= 50 {
            let base = items.count
            steps[0].detail = "Scanning the folder"
            let outcome = try await FolderScroller().scroll(ref, expected: listing.map { $0.items.count }, checkpoint: checkpoint) { n in
                self.steps[0].detail = "Scanning the folder, \(base + n) files found so far"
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
            log.error("Folder \(title ?? "") couldn't be read. \(e.localizedDescription)")
            let why = reason(e)
            items.append(FileItem(name: title ?? "Folder", ref: ref, path: path, status: .failed(why.text), needsSignIn: why.signIn))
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
            catch {
                log.error("\(name) couldn't be opened. \(error.localizedDescription)")
                let why = reason(error)
                items.append(FileItem(name: name, ref: found, path: path, status: .failed(why.text), needsSignIn: why.signIn))
            }
            steps[0].detail = "Scanning the folder, \(items.count) files found so far"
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
        let end = !isFolder || !usesScrolling || client.isSignedIn ? "" : scrollConfirmed ? ", end of folder reached" : ", but a full scan couldn't confirm it"
        steps[0].detail = "\(count(items.count)) found" + end
        if scrollConfirmed { log.info(steps[0].detail) } else { log.warning(steps[0].detail) }
    }

    // MARK: 2. Check space

    private func measure() async throws {
        begin(1, "Reading file sizes")
        let todo = items.indices.filter { (items[$0].status == .waiting || items[$0].isEarlier) && (items[$0].ref.kind.exportFormat == nil || client.isSignedIn) }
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
            for _ in 0..<max(4, limit) { try await add() }
            while let (i, result) = try await group.next() {
                switch result {
                case .success(let info) where items[i].isEarlier:
                    // Saved before. Fetch it again only if Drive has a different version now.
                    if info.size != items[i].size || items[i].modified != nil && info.modified != nil && info.modified != items[i].modified {
                        log.info("\(items[i].name) has changed on Drive since it was saved")
                        items[i].saved = nil
                        items[i].isEarlier = false
                        items[i].received = 0
                        items[i].size = info.size
                        items[i].modified = info.modified
                        items[i].crc32c = nil
                        items[i].status = .waiting
                        if let n = info.name { items[i].name = n }
                    }
                case .failure where items[i].isEarlier: break
                case .success(let info):
                    if let n = info.name { items[i].name = n }
                    items[i].size = info.size
                    items[i].crc32c = info.crc32c
                    items[i].modified = info.modified
                case .failure(let e):
                    let why = reason(e)
                    items[i].status = .failed(why.text)
                    items[i].needsSignIn = why.signIn
                    items[i].canRetry = (e as? DriveError) != .notDownloadable
                    log.error("\(items[i].name) failed. \(e.localizedDescription) \((e as? DriveError)?.reply ?? "")")
                }
                done += 1
                steps[1].detail = "Size \(done) of \(todo.count)"
                fraction = Double(done) / Double(todo.count)
                try await add()
            }
        }
        let need = items.filter { $0.status == .waiting }.reduce(Int64(0)) { $0 + max(0, ($1.size ?? 0) - $1.received) }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let values = try? destination.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // External and network disks report 0 for the first figure.
        let free = max(values?.volumeAvailableCapacityForImportantUsage ?? 0, Int64(values?.volumeAvailableCapacity ?? 0))
        if free > 0, need + 50 << 20 > free { throw DriveError.tooBig(need: need, free: free) }
        steps[1].state = .done
        steps[1].detail = !items.contains { $0.status == .waiting } ? "Nothing to download" : (need == 0 && todo.isEmpty ? "Google sets the size on export" : "\(formatBytes(need)) needed") + (free > 0 ? ", \(formatBytes(free)) free" : "")
        log.info(steps[1].detail)
    }

    // MARK: 3. Download

    private func downloadAndVerify() async throws {
        while true {
            try await download()
            try await verify()
            let again = items.indices.filter { items[$0].isBadCopy && items[$0].retries < Engine.mostRetries }
            if again.isEmpty { return }
            for i in again {
                makeReady(i)
                items[i].retries += 1
                log.warning("\(items[i].name) will be downloaded again, retry \(items[i].retries) of \(Engine.mostRetries)")
            }
        }
    }

    private func download() async throws {
        todo = items.indices.filter { items[$0].status == .waiting }
        begin(2, "")
        speeds = []
        fatal = nil
        if !items.isEmpty { try prepareFolders() }
        if !todo.isEmpty { log.info("Downloading up to \(limit) \(limit == 1 ? "file" : "files") at once") }
        let ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.report()
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        defer { ticker.cancel() }
        do { try await runQueue() } catch {
            // Let every file let go of the disk before its unfinished part is removed.
            for (i, w) in workers { w.cancel(); transfers[i]?.cancel() }
            while let w = workers.values.first { await w.value }
            throw error
        }
        current = nil
        remaining = nil
        let bad = failedIndices.count
        steps[2].state = bad == 0 ? .done : .failed
        steps[2].detail = "\(count(savedCount)) saved" + (bad == 0 ? "" : ", \(bad) failed")
    }

    /// Keeps up to `limit` files going, always taking the highest one in the list that is free.
    private func runQueue() async throws {
        while true {
            try await checkpoint()
            if let f = fatal { throw f }
            let now = Date()
            if let t = throttled, now > busyUntil.addingTimeInterval(30) {
                throttled = t + 1 < limit ? t + 1 : nil
                if throttled == nil { busyLevel = 0; log.info("Back to \(limit) files at once") }
                busyUntil = now
            }
            if now >= busyUntil {
                for i in todo.sorted() where workers.count < min(limit, throttled ?? limit) {
                    guard workers[i] == nil, [.waiting, .onHold, .paused].contains(items[i].status) else { continue }
                    startWorker(i)
                }
            }
            let first = workers.keys.min()
            if current != first { current = first }
            let open = todo.contains { [.waiting, .onHold, .paused].contains(items[$0].status) }
            if workers.isEmpty, !open {
                // Everything else has had its turn, so go back to what failed.
                let again = items.indices.filter { if case .willRetry = items[$0].status { return true } else { return false } }
                if again.isEmpty { return }
                let delay = retryDelays[min(items[again[0]].retries, retryDelays.count - 1)]
                subline = "Retrying \(count(again.count)) in a few seconds…"
                let end = Date().addingTimeInterval(delay)
                while Date() < end { try await checkpoint(); try await Task.sleep(nanoseconds: 50_000_000) }
                for i in again { if case .willRetry(let n) = items[i].status { items[i].retries = n; items[i].status = .waiting } }
                continue
            }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
    }

    private func startWorker(_ i: Int) {
        let again = items[i].status != .waiting
        if again { log.info("\(items[i].name) continues at \(formatBytes(items[i].received))") }
        else if items[i].retries > 0 { log.info("\(items[i].name) retry \(items[i].retries) of \(Engine.mostRetries) started") }
        else { log.info("\(items[i].name) started") }
        items[i].status = .downloading
        workers[i] = Task { @MainActor in
            await self.attempt(i)
            self.workers[i] = nil
        }
    }

    /// Downloads one file. If it fails, the others go on and this one waits for its retry.
    private func attempt(_ i: Int) async {
        let began = Date()
        do {
            try await fetch(i)
            items[i].status = .downloaded
            newlySaved += 1
            log.info("\(items[i].name) downloaded, \(formatBytes(items[i].received)) in \(max(1, Int(Date().timeIntervalSince(began).rounded()))) s")
        } catch {
            let sink = partials[items[i].id], id = items[i].id
            items[i].received = sink?.count ?? items[i].received
            if isStopping || fatal != nil { return }
            if error is CancellationError {
                if items[i].status == .onHold { log.info("\(items[i].name) on hold at \(formatBytes(items[i].received))") }
                else { items[i].status = .waiting }
                return
            }
            let e = error as? DriveError, why = error.localizedDescription, reply = e?.reply ?? "", retries = items[i].retries
            if e?.isBusy == true, strikes[id, default: 0] < 5 {
                // Google asked for fewer requests. That isn't the file's fault, so it keeps its retries.
                strikes[id, default: 0] += 1
                items[i].status = items[i].received > 0 ? .onHold : .waiting
                slowDown(reply)
                return
            }
            let tried = retries == 0 ? "failed" : "retry \(retries) of \(Engine.mostRetries) failed"
            if e?.isTemporary == true, retries < Engine.mostRetries {
                items[i].status = .willRetry(retries + 1)
                log.warning("\(items[i].name) \(tried) at \(formatBytes(items[i].received)), will retry later. \(why) \(reply)")
                return
            }
            var useful = e?.isTemporary == true
            if case .quota = e { useful = true }
            if recents == nil || !useful || sink?.count == 0 {
                sink?.discard()
                partials[id] = nil
            }
            items[i].received = 0
            let shown = reason(error)
            items[i].status = .failed(shown.text)
            items[i].needsSignIn = shown.signIn
            if e == .notDownloadable { items[i].canRetry = false }
            log.error("\(items[i].name) \(tried), left for manual retry. \(why) \(reply)")
            // A full disk or missing folder will fail every other file too.
            if case .disk = e, !FileManager.default.isWritableFile(atPath: destination.path) { fatal = error }
        }
    }

    private func slowDown(_ reply: String) {
        // Several files are usually turned away together; that counts once.
        guard Date() >= busyUntil else { return }
        throttled = max(1, (throttled ?? limit) / 2)
        let delay = busyDelays[min(busyLevel, busyDelays.count - 1)]
        busyLevel += 1
        busyUntil = Date().addingTimeInterval(delay)
        log.warning("Google is busy. Waiting \(Int(delay.rounded(.up))) s, then \(throttled!) at once. \(reply)")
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

    private func report() {
        guard steps[2].state == .active else { return }
        for i in workers.keys {
            guard let s = partials[items[i].id], [.downloading, .paused, .onHold].contains(items[i].status) else { continue }
            let got = s.count
            if items[i].received != got { items[i].received = got }
        }
        var done: Int64 = 0, expected: Int64 = 0, finished = 0, known = false
        for k in items.indices {
            if items[k].status.isSaved { finished += 1 }
            guard !items[k].status.isFailed else { continue }
            if items[k].size != nil { known = true }
            done += items[k].received
            expected += items[k].size ?? items[k].received
        }
        fraction = known && expected > 0 ? min(1, Double(done) / Double(expected)) : Double(finished) / Double(max(1, items.count))
        let title = known ? "\(formatBytes(done)) of \(formatBytes(expected))" : "\(formatBytes(done)) so far"
        if headline != title { headline = title }
        let detail: String
        if workers.count == 1, let i = workers.keys.first {
            let retry = items[i].retries > 0 ? ", retry \(items[i].retries) of \(Engine.mostRetries)" : ""
            detail = (isPaused ? "Paused at file " : "File ") + "\(i + 1) of \(items.count)" + retry
        } else {
            detail = "\(savedCount) of \(items.count) saved, " + (isPaused ? "paused" : "\(workers.count) downloading")
        }
        if steps[2].detail != detail { steps[2].detail = detail }
        guard !isPaused, !offline, !workers.isEmpty || Date() < busyUntil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let last = speeds.last, done < last.bytes { speeds = [] }
        speeds.append((now, done))
        speeds.removeAll { now - $0.time > 8 }
        guard let first = speeds.first, now - first.time > 1 else { return }
        let rate = Double(done - first.bytes) / (now - first.time)
        var text: String, left: String?
        if rate < 1 { text = throttled != nil ? "Google is busy. Waiting a moment…" : "Waiting for Google Drive…" }
        else {
            text = "\(formatBytes(Int64(rate)))/s"
            if known { left = timeLeft(Double(expected - done) / rate) }
            if let t = throttled { text += ". Google is busy, so \(t) at once for now" }
        }
        let later = waitingForRetry
        if later > 0 { text += ". \(count(later)) will be retried." }
        if subline != text { subline = text }
        if remaining != left { remaining = left }
    }

    private func timeLeft(_ s: Double) -> String {
        if s < 60 { return "Less than a minute left" }
        let m = Int((s / 60).rounded())
        return m < 60 ? "About \(m) min left" : "About \(m / 60) h \(m % 60) min left"
    }

    /// Downloads one file, continuing from the last byte after a pause, or on a retry after a dropped connection.
    private func fetch(_ i: Int) async throws {
        let item = items[i]
        let folder = rootName == nil ? root! : item.path.reduce(root!) { $0.appendingPathComponent($1) }
        var name = safeName(item.name)
        if let ext = item.ref.kind.exportFormat, !name.lowercased().hasSuffix("." + ext) { name += "." + ext }
        let sink = partials[item.id] ?? Sink(freeURL(folder.appendingPathComponent("." + name + RecentDownload.partSuffix)), expected: item.size)
        partials[item.id] = sink
        try sink.open()
        defer {
            transfers[i] = nil
            sink.close()
        }
        while true {
            try await checkpoint()
            if items[i].status != .downloading { items[i].status = .downloading }
            if item.ref.kind.exportFormat != nil { try sink.restart(at: 0) }
            let offset = sink.count
            let client = self.client
            let t = Task.detached {
                try await client.content(item.ref, offset: offset, unchangedSince: sink.modified ?? item.modified,
                                         onStart: sink.begin, onData: sink.write)
            }
            transfers[i] = t
            do {
                try await t.value
                if let want = sink.expected, sink.count != want { throw DriveError.interrupted }
                break
            } catch is CancellationError {
                try Task.checkCancellation()
                // Paused: the part-finished file stays, and the loop waits at the checkpoint.
                continue
            } catch let e as DriveError where e.isTemporary {
                if sink.takeRestart() {
                    log.warning("\(item.name) changed on Drive, starting it again")
                    continue
                }
                if !e.isBusy, try await waitForConnection() { continue }
                throw e
            }
        }
        do {
            try sink.synchronize()
            // A single Google Doc link carries no name until Google exports it.
            if rootName == nil, item.ref.kind.exportFormat != nil, let real = sink.name { name = safeName(real) }
            let final = freeURL(folder.appendingPathComponent(name))
            try FileManager.default.moveItem(at: sink.url, to: final)
            items[i].saved = final
            items[i].name = final.lastPathComponent
            if rootName == nil { resultURL = final }
        } catch { throw DriveError.disk(error.localizedDescription) }
        partials[item.id] = nil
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
                reject(i, "Missing from the folder")
                continue
            }
            if item.ref.kind.exportFormat != nil {
                if onDisk > 0 { items[i].status = .exported } else { reject(i, "Google sent an empty file") }
                continue
            }
            // Drive sent the size and checksum along with the file, so there is rarely a need to ask again.
            var truth = RemoteInfo(name: nil, size: item.size, crc32c: item.crc32c, modified: nil)
            if truth.size == nil {
                do {
                    let fresh = try await retrying { try await self.client.info(item.ref) }
                    if fresh.size != nil { truth = fresh }
                } catch is CancellationError { throw CancellationError() } catch {}
            }
            if truth.size != onDisk { reject(i, "Size differs from Drive"); continue }
            if let want = truth.crc32c {
                let md5 = want.hasPrefix("md5:")
                let got = try await Task.detached(priority: .userInitiated) { try md5 ? "md5:" + Engine.md5(url) : Engine.checksum(url) }.value
                if got != want { reject(i, "Contents differ from Drive"); continue }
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
        if bad == 0 { log.info(steps[3].detail) } else { log.warning(steps[3].detail) }
    }

    private func reject(_ i: Int, _ why: String) {
        items[i].status = .failed(why)
        items[i].isBadCopy = true
        log.error("\(items[i].name) failed its check. \(why)")
    }

    nonisolated static func md5(_ url: URL) throws -> String {
        do {
            let h = try FileHandle(forReadingFrom: url)
            defer { try? h.close() }
            var m = Insecure.MD5()
            while try autoreleasepool(invoking: {
                guard let d = try h.read(upToCount: 4 << 20), !d.isEmpty else { return false }
                m.update(data: d)
                return true
            }) {}
            return m.finalize().map { String(format: "%02x", $0) }.joined()
        } catch { throw DriveError.disk(error.localizedDescription) }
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
    let url: URL
    private let lock = NSLock()
    private var handle: FileHandle?
    private var mustRestart = false
    private var written: Int64 = 0
    private var want: Int64?
    private var stamp: String?
    private var title: String?
    private var sum: String?
    private var changed = false

    init(_ url: URL, expected: Int64?, count: Int64 = 0, modified: String? = nil, crc32c: String? = nil) {
        self.url = url
        want = expected
        written = count
        stamp = modified
        sum = crc32c
    }

    func open() throws {
        let files = FileManager.default
        if written == 0 || !files.fileExists(atPath: url.path) {
            lock.withLock { written = 0 }
            guard files.createFile(atPath: url.path, contents: nil) else { throw DriveError.disk("can't write to \(url.deletingLastPathComponent().lastPathComponent)") }
        }
        do { handle = try FileHandle(forWritingTo: url) } catch { throw DriveError.disk(error.localizedDescription) }
    }

    func close() { try? handle?.close(); handle = nil }
    func synchronize() throws { try handle?.synchronize() }
    func discard() { close(); try? FileManager.default.removeItem(at: url) }
    func takeRestart() -> Bool { lock.withLock { defer { mustRestart = false }; return mustRestart } }

    var count: Int64 { lock.withLock { written } }
    var expected: Int64? { lock.withLock { want } }
    var modified: String? { lock.withLock { stamp } }
    var name: String? { lock.withLock { title } }
    var crc32c: String? { lock.withLock { sum } }
    var replaced: Bool { lock.withLock { changed } }

    func restart(at offset: Int64) throws {
        do { try handle?.truncate(atOffset: UInt64(offset)); try handle?.seek(toOffset: UInt64(offset)) }
        catch { throw DriveError.disk(error.localizedDescription) }
        lock.withLock { written = offset }
    }

    func begin(_ info: RemoteInfo, _ start: Int64) throws -> Bool {
        if start > 0, info.size != expected || start > count {
            // The file changed on Drive, so the first part no longer belongs to it.
            try restart(at: 0)
            lock.withLock { want = info.size; changed = true; stamp = nil; mustRestart = true }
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
        do { try handle?.write(contentsOf: d) } catch { throw DriveError.disk(error.localizedDescription) }
        lock.withLock { written += Int64(d.count) }
    }
}

/// Knows whether the Mac has a network connection at all.
final class Connection: @unchecked Sendable {
    static let shared = Connection()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var online = true

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self = self else { return }
            self.lock.withLock { self.online = path.status != .unsatisfied }
        }
        monitor.start(queue: DispatchQueue(label: "connection"))
    }

    func isOnline() -> Bool { lock.withLock { online } }
}
