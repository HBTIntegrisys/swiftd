import Foundation

struct RemoteInfo {
    var name: String?
    var size: Int64?
    var crc32c: String?
    var modified: String?
}

struct ListedItem {
    var name: String
    var link: String
}

/// Talks to Google Drive. Strictly read-only: it can only send plain GET requests to Google over https.
final class DriveClient {
    private let config: URLSessionConfiguration
    private let lock = NSLock()
    /// Connections ready to be used again. One is used by one request at a time, because requests that share a
    /// connection also share its speed.
    private var idle: [URLSession] = []

    deinit { idle.forEach { $0.invalidateAndCancel() } }

    /// When set and signed in, Google's Drive API is used, which sees everything the account can open.
    let auth: GoogleAuth?
    var isSignedIn: Bool { auth?.isSignedIn == true }

    init(protocolClasses: [AnyClass]? = nil, auth: GoogleAuth? = nil) {
        self.auth = auth
        config = .ephemeral
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 7 * 24 * 3600
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0", "Accept-Encoding": "identity", "Accept-Language": "en"]
        if let p = protocolClasses { config.protocolClasses = p }
    }

    static func isAllowed(_ r: URLRequest) -> Bool {
        guard let u = r.url, u.scheme == "https", let h = u.host?.lowercased() else { return false }
        return (r.httpMethod ?? "GET") == "GET" && r.httpBody == nil && r.httpBodyStream == nil
            && (h.hasSuffix(".google.com") || h.hasSuffix(".googleusercontent.com") || h == "www.googleapis.com")
    }

    /// Runs one request. `onResponse` decides whether to read the body; `onData` runs in order on a private queue.
    func perform(_ request: URLRequest,
                 onResponse: @escaping (HTTPURLResponse) throws -> Bool,
                 onData: @escaping (Data) throws -> Void) async throws {
        let session = lock.withLock { idle.popLast() } ?? URLSession(configuration: config)
        do {
            try await DriveClient.perform(request, session: session, allows: DriveClient.isAllowed, onResponse: onResponse, onData: onData)
        } catch {
            // After a lost connection, start with a fresh one.
            if (error as? DriveError) == .interrupted { session.invalidateAndCancel() } else { lock.withLock { idle.append(session) } }
            throw error
        }
        lock.withLock { idle.append(session) }
    }

    /// `allows` is asked about the request and about every redirect.
    static func perform(_ request: URLRequest, session: URLSession, allows: @escaping (URLRequest) -> Bool,
                        onResponse: @escaping (HTTPURLResponse) throws -> Bool,
                        onData: @escaping (Data) throws -> Void) async throws {
        guard allows(request) else { throw DriveError.blocked(request.url?.host ?? "?") }
        let job = Transfer(allows: allows, onResponse: onResponse, onData: onData)
        let task = session.dataTask(with: request)
        task.delegate = job
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                job.start(c)
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func page(_ url: URL) async throws -> (text: String, finalURL: URL) {
        var body = Data(), final = url, status = 0
        try await perform(URLRequest(url: url), onResponse: { r in
            final = r.url ?? url
            status = r.statusCode
            if final.host == "accounts.google.com" { throw DriveError.noAccess }
            return true
        }, onData: { body.append($0) })
        let text = String(decoding: body, as: UTF8.self)
        // A folder may hold a file called "Quota exceeded", so judge the wording only when Google refused.
        if !(200...299).contains(status), let e = DriveError.refusal(status, text) { throw e }
        return (text, final)
    }

    /// open?id= links do not say what they are; Google's redirect does.
    func resolve(_ ref: DriveRef) async throws -> DriveRef {
        if isSignedIn { return try await apiResolve(ref) }
        guard ref.kind == .unknown else { return ref }
        var c = URLComponents(string: "https://drive.google.com/open")!
        c.queryItems = [.init(name: "id", value: ref.id)] + (ref.key.map { [.init(name: "resourcekey", value: $0)] } ?? [])
        let (_, final) = try await page(c.url!)
        if var found = try? parseLink(final.absoluteString), found.kind != .unknown {
            found.key = found.key ?? ref.key
            return found
        }
        return DriveRef(kind: .file, id: ref.id, key: ref.key)
    }

    /// Drive's public listing of a folder, which is not paged like the folder page.
    func listFolder(_ ref: DriveRef) async throws -> (title: String, items: [ListedItem]) {
        if isSignedIn { return try await apiList(ref) }
        var c = URLComponents(string: "https://drive.google.com/embeddedfolderview")!
        c.queryItems = [.init(name: "id", value: ref.id)] + (ref.key.map { [.init(name: "resourcekey", value: $0)] } ?? [])
        return try DriveClient.parseListing(try await page(c.url!).text)
    }

    static func parseListing(_ html: String) throws -> (title: String, items: [ListedItem]) {
        let blocks = html.components(separatedBy: "class=\"flip-entry\"").dropFirst()
        let items = blocks.compactMap { block -> ListedItem? in
            guard let link = firstMatch("href=\"([^\"]+)\"", block),
                  let name = firstMatch("class=\"flip-entry-title\"[^>]*>(.*?)</div>", block, .dotMatchesLineSeparators)
            else { return nil }
            return ListedItem(name: unescapeHTML(name[1]).trimmingCharacters(in: .whitespacesAndNewlines), link: unescapeHTML(link[1]))
        }
        guard items.count == blocks.count, !blocks.isEmpty || html.contains("flip-") else { throw DriveError.listing }
        let title = firstMatch("<title>(.*?)</title>", html, .dotMatchesLineSeparators).map { unescapeHTML($0[1]) } ?? ""
        return (title.trimmingCharacters(in: .whitespacesAndNewlines), items)
    }

    static func contentURL(_ ref: DriveRef, extra: [String: String] = [:]) -> URL {
        var c: URLComponents
        var q: [String: String] = [:]
        switch ref.kind {
        case .presentation, .drawings:
            c = URLComponents(string: "https://docs.google.com/\(ref.kind.rawValue)/d/\(ref.id)/export/\(ref.kind.exportFormat!)")!
        case .document, .spreadsheets:
            c = URLComponents(string: "https://docs.google.com/\(ref.kind.rawValue)/d/\(ref.id)/export")!
            q["format"] = ref.kind.exportFormat!
        default:
            c = URLComponents(string: "https://drive.usercontent.google.com/download")!
            q = ["id": ref.id, "export": "download", "confirm": "t"]
        }
        if let k = ref.key { q["resourcekey"] = k }
        q.merge(extra) { _, new in new }
        if !q.isEmpty { c.queryItems = q.sorted { $0.key < $1.key }.map { .init(name: $0.key, value: $0.value) } }
        return c.url!
    }

    /// Opens the file's content, stepping through Google's large-file notice if it appears.
    /// `offset` asks to continue a part-downloaded file; `onStart` is told where the data really begins.
    func content(_ ref: DriveRef, offset: Int64 = 0, unchangedSince: String? = nil, firstByteOnly: Bool = false,
                 onStart: @escaping (RemoteInfo, Int64) throws -> Bool,
                 onData: @escaping (Data) throws -> Void) async throws {
        if isSignedIn { return try await apiContent(ref, offset: offset, onStart: onStart, onData: onData) }
        var extra: [String: String] = [:]
        for _ in 0..<2 {
            var request = URLRequest(url: DriveClient.contentURL(ref, extra: extra))
            if firstByteOnly { request.setValue("bytes=0-0", forHTTPHeaderField: "Range") }
            if offset > 0 {
                request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
                if let m = unchangedSince { request.setValue(m, forHTTPHeaderField: "If-Range") }
            }
            var isFile = false, wantsBody = true, page = Data(), status = 0
            try await perform(request, onResponse: { r in
                if r.statusCode == 416 { throw firstByteOnly ? DriveError.http(416) : .interrupted }
                if r.url?.host == "accounts.google.com" { throw DriveError.noAccess }
                status = r.statusCode
                let disposition = r.value(forHTTPHeaderField: "Content-Disposition")
                isFile = disposition != nil && (200...299).contains(status)
                guard isFile else { return true }
                var info = RemoteInfo(name: disposition.flatMap(DriveClient.fileName), size: nil, crc32c: nil,
                                      modified: r.value(forHTTPHeaderField: "Last-Modified"))
                if let h = r.value(forHTTPHeaderField: "x-goog-hash"), let m = firstMatch("crc32c=([A-Za-z0-9+/=]+)", h) { info.crc32c = m[1] }
                var start: Int64 = 0
                if r.statusCode == 206 {
                    guard let cr = r.value(forHTTPHeaderField: "Content-Range"),
                          let m = firstMatch("bytes (\\d+)-\\d+/(\\d+)", cr) else { throw DriveError.interrupted }
                    start = Int64(m[1])!
                    info.size = Int64(m[2])!
                } else if r.value(forHTTPHeaderField: "Content-Encoding") == nil {
                    info.size = r.value(forHTTPHeaderField: "Content-Length").flatMap { Int64($0) }
                }
                wantsBody = try onStart(info, start)
                return wantsBody
            }, onData: { d in
                if isFile { try onData(d) } else if page.count < 1 << 20 { page.append(d) }
            })
            if isFile { return }
            let text = String(decoding: page, as: UTF8.self)
            if let e = DriveError.refusal(status, text) { throw e }
            for tag in allMatches("<input[^>]*>", text) {
                if let n = firstMatch("name=\"([^\"]*)\"", tag[0]), let v = firstMatch("value=\"([^\"]*)\"", tag[0]) {
                    extra[unescapeHTML(n[1])] = unescapeHTML(v[1])
                }
            }
            if extra["confirm"] == nil { break }
        }
        throw DriveError.notDownloadable
    }

    /// Reads a file's name and size by asking for its first byte only, so that it isn't counted as another download.
    /// Google answers this even for a file it has blocked; that shows up when the download starts.
    func info(_ ref: DriveRef) async throws -> RemoteInfo {
        if isSignedIn { return try await apiInfo(ref) }
        var out = RemoteInfo()
        do {
            try await content(ref, firstByteOnly: true, onStart: { info, _ in out = info; return false }, onData: { _ in })
        } catch DriveError.http(416) {
            // An empty file has no first byte.
            try await content(ref, onStart: { info, _ in out = info; return false }, onData: { _ in })
        }
        return out
    }

    static func fileName(_ disposition: String) -> String? {
        if let m = firstMatch("filename\\*=UTF-8''([^;]+)", disposition, .caseInsensitive) { return m[1].removingPercentEncoding }
        guard let m = firstMatch("filename=\"([^\"]+)\"", disposition) else { return nil }
        // Headers may be decoded as latin-1 while Google sends UTF-8.
        if let d = m[1].data(using: .isoLatin1), let s = String(data: d, encoding: .utf8) { return s }
        return m[1]
    }
}

// MARK: Google's Drive API, when signed in

extension DriveClient {
    private static let fields = "id,name,mimeType,size,md5Checksum,modifiedTime,resourceKey,shortcutDetails(targetId,targetMimeType,targetResourceKey)"
    private static let native: [String: DriveKind] = [
        "application/vnd.google-apps.folder": .folder, "application/vnd.google-apps.document": .document,
        "application/vnd.google-apps.spreadsheet": .spreadsheets, "application/vnd.google-apps.presentation": .presentation,
        "application/vnd.google-apps.drawing": .drawings,
    ]
    private static let exportTypes: [DriveKind: String] = [
        .document: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        .spreadsheets: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        .presentation: "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        .drawings: "image/png",
    ]

    static func apiURL(_ path: String, _ query: [String: String]) -> URL {
        var c = URLComponents(string: "https://www.googleapis.com/drive/v3/" + path)!
        c.queryItems = (query.merging(["supportsAllDrives": "true"]) { a, _ in a }).sorted { $0.key < $1.key }.map { .init(name: $0.key, value: $0.value) }
        return c.url!
    }

    /// One request to the API, signed with the account. Tries once more with a fresh token if Google asks.
    private func apiRequest(_ url: URL, ref: DriveRef?, range: String? = nil,
                            onResponse: @escaping (HTTPURLResponse) throws -> Bool, onData: @escaping (Data) throws -> Void) async throws {
        guard let auth = auth else { throw DriveError.signedOut }
        for attempt in 0..<2 {
            guard let token = try? await auth.token(forceNew: attempt > 0) else { throw DriveError.signedOut }
            var r = URLRequest(url: url)
            r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            if let ref = ref, let key = ref.key { r.setValue("\(ref.id)/\(key)", forHTTPHeaderField: "X-Goog-Drive-Resource-Keys") }
            if let range = range { r.setValue(range, forHTTPHeaderField: "Range") }
            var status = 0, failure = Data()
            try await perform(r, onResponse: { h in
                status = h.statusCode
                return (200...299).contains(status) ? try onResponse(h) : true
            }, onData: { d in
                if (200...299).contains(status) { try onData(d) } else if failure.count < 65536 { failure.append(d) }
            })
            if (200...299).contains(status) { return }
            if status == 401, attempt == 0 { continue }
            throw DriveClient.apiError(status, failure)
        }
    }

    static func apiError(_ status: Int, _ body: Data) -> DriveError {
        let e = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["error"] as? [String: Any]
        let reason = ((e?["errors"] as? [[String: Any]])?.first?["reason"] as? String) ?? ""
        let said = plainText(e?["message"] as? String ?? "")
        switch reason {
        case "downloadQuotaExceeded", "quotaExceeded", "dailyLimitExceeded": return .quota(said)
        case "userRateLimitExceeded", "rateLimitExceeded", "sharingRateLimitExceeded": return .busy(said)
        case "cannotDownloadFile", "cannotDownloadAbusiveFile", "cannotExportFile", "fileNotDownloadable": return .notDownloadable
        case "exportSizeLimitExceeded": return .tooLargeToExport
        default: break
        }
        switch status {
        case 401: return .signedOut
        case 403, 404: return .noAccess
        case 429, 503: return .busy(said)
        default: return .http(status)
        }
    }

    private func apiJSON(_ url: URL, ref: DriveRef?) async throws -> [String: Any] {
        var body = Data()
        try await apiRequest(url, ref: ref, onResponse: { _ in true }, onData: { body.append($0) })
        guard let j = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { throw DriveError.http(200) }
        return j
    }

    private func meta(_ ref: DriveRef) async throws -> [String: Any] {
        try await apiJSON(DriveClient.apiURL("files/\(ref.id)", ["fields": DriveClient.fields]), ref: ref)
    }

    /// Turns API metadata into what the rest of SwiftD uses, following shortcuts to what they point at.
    static func ref(_ f: [String: Any], key: String? = nil) -> (ref: DriveRef?, name: String) {
        let name = f["name"] as? String ?? "untitled"
        var id = f["id"] as? String ?? "", type = f["mimeType"] as? String ?? "", k = (f["resourceKey"] as? String) ?? key
        if type == "application/vnd.google-apps.shortcut", let s = f["shortcutDetails"] as? [String: Any] {
            id = s["targetId"] as? String ?? id
            type = s["targetMimeType"] as? String ?? type
            k = s["targetResourceKey"] as? String
        }
        if let kind = native[type] { return (DriveRef(kind: kind, id: id, key: k), name) }
        // Forms, sites, maps and the like have nothing to download.
        if type.hasPrefix("application/vnd.google-apps.") { return (nil, name) }
        return (DriveRef(kind: .file, id: id, key: k), name)
    }

    fileprivate func apiResolve(_ ref: DriveRef) async throws -> DriveRef {
        guard let r = DriveClient.ref(try await meta(ref), key: ref.key).ref else { throw DriveError.unsupported }
        return r
    }

    fileprivate func apiList(_ folder: DriveRef) async throws -> (title: String, items: [ListedItem]) {
        let title = try await meta(folder)["name"] as? String ?? ""
        var items: [ListedItem] = [], page: String?
        repeat {
            var q = ["q": "'\(folder.id)' in parents and trashed = false", "fields": "nextPageToken,files(\(DriveClient.fields))",
                     "pageSize": "1000", "orderBy": "folder,name_natural", "includeItemsFromAllDrives": "true"]
            if let p = page { q["pageToken"] = p }
            let j = try await apiJSON(DriveClient.apiURL("files", q), ref: folder)
            for f in j["files"] as? [[String: Any]] ?? [] {
                let (r, name) = DriveClient.ref(f)
                // The link form lets the rest of SwiftD treat both ways of listing the same.
                items.append(ListedItem(name: name, link: r.map(DriveClient.link) ?? "https://docs.google.com/forms/d/\(f["id"] as? String ?? "")/edit"))
            }
            page = j["nextPageToken"] as? String
        } while page != nil
        return (title, items)
    }

    static func link(_ r: DriveRef) -> String {
        let key = r.key.map { "?resourcekey=" + $0 } ?? ""
        switch r.kind {
        case .folder: return "https://drive.google.com/drive/folders/\(r.id)\(key)"
        case .document, .spreadsheets, .presentation, .drawings: return "https://docs.google.com/\(r.kind.rawValue)/d/\(r.id)/edit\(key)"
        default: return "https://drive.google.com/file/d/\(r.id)/view\(key)"
        }
    }

    fileprivate func apiInfo(_ ref: DriveRef) async throws -> RemoteInfo {
        let f = try await meta(ref)
        return RemoteInfo(name: f["name"] as? String, size: (f["size"] as? String).flatMap { Int64($0) },
                          crc32c: (f["md5Checksum"] as? String).map { "md5:" + $0 }, modified: f["modifiedTime"] as? String)
    }

    fileprivate func apiContent(_ ref: DriveRef, offset: Int64, onStart: @escaping (RemoteInfo, Int64) throws -> Bool,
                                onData: @escaping (Data) throws -> Void) async throws {
        let isExport = ref.kind.exportFormat != nil
        let url = isExport ? DriveClient.apiURL("files/\(ref.id)/export", ["mimeType": DriveClient.exportTypes[ref.kind]!])
                           : DriveClient.apiURL("files/\(ref.id)", ["alt": "media", "acknowledgeAbuse": "false"])
        try await apiRequest(url, ref: ref, range: offset > 0 && !isExport ? "bytes=\(offset)-" : nil, onResponse: { h in
            var info = RemoteInfo()
            var start: Int64 = 0
            if h.statusCode == 206, let cr = h.value(forHTTPHeaderField: "Content-Range"), let m = firstMatch("bytes (\\d+)-\\d+/(\\d+)", cr) {
                start = Int64(m[1])!
                info.size = Int64(m[2])!
            } else if h.value(forHTTPHeaderField: "Content-Encoding") == nil, !isExport {
                info.size = h.value(forHTTPHeaderField: "Content-Length").flatMap { Int64($0) }
            }
            return try onStart(info, start)
        }, onData: onData)
    }
}

private final class Transfer: NSObject, URLSessionDataDelegate {
    private let allows: (URLRequest) -> Bool
    private let onResponse: (HTTPURLResponse) throws -> Bool
    private let onData: (Data) throws -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var failure: Error?
    private var declined = false

    init(allows: @escaping (URLRequest) -> Bool, onResponse: @escaping (HTTPURLResponse) throws -> Bool, onData: @escaping (Data) throws -> Void) {
        self.allows = allows
        self.onResponse = onResponse
        self.onData = onData
    }

    func start(_ c: CheckedContinuation<Void, Error>) { continuation = c }

    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        if allows(request) { return completionHandler(request) }
        failure = DriveError.blocked(request.url?.host ?? "?")
        completionHandler(nil)
        task.cancel()
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard failure == nil, let http = response as? HTTPURLResponse else { return completionHandler(.cancel) }
        do {
            declined = try !onResponse(http)
            completionHandler(declined ? .cancel : .allow)
        } catch {
            failure = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        do { try onData(data) } catch { failure = error; dataTask.cancel() }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let c = continuation
        continuation = nil
        if let f = failure { c?.resume(throwing: f) }
        else if declined || error == nil { c?.resume() }
        else if (error as? URLError)?.code == .cancelled { c?.resume(throwing: CancellationError()) }
        else { c?.resume(throwing: DriveError.interrupted) }
    }
}
