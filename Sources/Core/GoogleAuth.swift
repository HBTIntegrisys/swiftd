import AppKit
import CryptoKit
import Network
import Security

/// A person's own Google Cloud client (a Desktop app client), so that sign-in doesn't depend on anyone else's project.
struct GoogleClient: Equatable {
    var id: String
    var secret: String

    /// Checks what was typed; returns why it can't be used, or nil.
    static func problem(id: String, secret: String) -> String? {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines), secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if firstMatch("^[0-9]+-[a-z0-9]+\\.apps\\.googleusercontent\\.com$", id) == nil { return "Enter a client ID ending in .apps.googleusercontent.com" }
        if secret.isEmpty { return "Enter the client secret" }
        if secret.contains(" ") || secret.count < 10 { return "That doesn't look like a client secret" }
        return nil
    }

    /// The end of the ID, enough to tell clients apart.
    var shortID: String { "…" + id.replacingOccurrences(of: ".apps.googleusercontent.com", with: "").suffix(5) }
}

enum SignInError: LocalizedError, Equatable {
    case notSetUp, cancelled, denied, noDrivePermission, timedOut, failed(String), signedOut
    var errorDescription: String? {
        switch self {
        case .notSetUp: return "Sign-in isn't set up in this copy of SwiftD."
        case .cancelled: return "Sign-in was cancelled."
        case .denied: return "Permission wasn't given in the browser."
        case .noDrivePermission: return "SwiftD needs permission to view your Drive files. Sign in again and leave that box ticked."
        case .timedOut: return "Sign-in took too long. Try again."
        case .failed(let why): return "Sign-in didn't finish: \(why)"
        case .signedOut: return "Google ended SwiftD's access. Sign in again."
        }
    }
}

/// Where the long-lived sign-in is kept.
protocol TokenStore: AnyObject {
    func load() -> (token: String, email: String)?
    func save(token: String, email: String)
    func remove()
}

/// The Mac's Keychain, so that the sign-in is encrypted and not a plain file.
final class KeychainStore: TokenStore {
    private let service: String
    init(service: String = "local.swiftd.google-sign-in") { self.service = service }

    private var query: [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] }

    func load() -> (token: String, email: String)? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let item = out as? [String: Any],
              let data = item[kSecValueData as String] as? Data, let token = String(data: data, encoding: .utf8) else { return nil }
        return (token, item[kSecAttrAccount as String] as? String ?? "")
    }

    func save(token: String, email: String) {
        remove()
        var q = query
        q[kSecAttrAccount as String] = email
        q[kSecAttrLabel as String] = "SwiftD Google sign-in"
        q[kSecValueData as String] = Data(token.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }

    func remove() { SecItemDelete(query as CFDictionary) }
}

final class MemoryStore: TokenStore {
    var item: (token: String, email: String)?
    func load() -> (token: String, email: String)? { item }
    func save(token: String, email: String) { item = (token, email) }
    func remove() { item = nil }
}

/// Signs in with Google in the browser and hands out short-lived access tokens.
/// The only writing requests SwiftD ever sends go to Google's sign-in service, never to Drive.
final class GoogleAuth: @unchecked Sendable {
    static let scope = "https://www.googleapis.com/auth/drive.readonly"
    static let authURL = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!
    static let revokeURL = URL(string: "https://oauth2.googleapis.com/revoke")!

    private let store: TokenStore
    private let clientStore: TokenStore
    private var savedClient: GoogleClient?
    var client: GoogleClient? { lock.withLock { savedClient } }
    private let session: URLSession
    private let lock = NSLock()
    private var refresh: String?
    private var access: (token: String, until: Date)?
    private(set) var email: String?
    /// Set when Google refused the saved sign-in, so the window can ask to sign in again.
    private(set) var expired = false
    var onChange: (() -> Void)?

    init(store: TokenStore = KeychainStore(), clientStore: TokenStore = KeychainStore(service: "local.swiftd.google-client"),
         protocolClasses: [AnyClass]? = nil) {
        self.store = store
        self.clientStore = clientStore
        // Kept like a sign-in: the secret as the item's data, the ID as its account.
        if let c = clientStore.load(), !c.email.isEmpty { savedClient = GoogleClient(id: c.email, secret: c.token) }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        if let p = protocolClasses { config.protocolClasses = p }
        session = URLSession(configuration: config)
        if let saved = store.load() { refresh = saved.token; email = saved.email }
    }

    var isSignedIn: Bool { lock.withLock { refresh != nil } }

    /// A current access token, or nil when signed out.
    func token(forceNew: Bool = false) async throws -> String? {
        let (r, a) = lock.withLock { (refresh, access) }
        guard let refresh = r else { return nil }
        if !forceNew, let a = a, a.until.timeIntervalSinceNow > 60 { return a.token }
        guard let c = client else { throw SignInError.notSetUp }
        let reply: [String: Any]
        do {
            reply = try await post(GoogleAuth.tokenURL, ["client_id": c.id, "client_secret": c.secret, "refresh_token": refresh, "grant_type": "refresh_token"])
        } catch SignInError.failed(let why) where why.contains("invalid_grant") {
            // Revoked in the Google account, password changed, or unused for months.
            lock.withLock { self.refresh = nil; self.access = nil; expired = true }
            store.remove()
            onChange?()
            throw SignInError.signedOut
        }
        guard let t = reply["access_token"] as? String else { throw SignInError.failed("no access token") }
        lock.withLock { access = (t, Date().addingTimeInterval(Double(reply["expires_in"] as? Int ?? 3600))) }
        return t
    }

    /// Opens Google's sign-in page and waits for the browser to come back to SwiftD.
    func signIn(open: (URL) -> Void = { NSWorkspace.shared.open($0) }, timeout: Double = 300) async throws {
        guard let c = client else { throw SignInError.notSetUp }
        let verifier = GoogleAuth.random(48), state = GoogleAuth.random(24)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let listener = try LoopbackListener()
        defer { listener.stop() }
        let port = try await listener.start()
        let redirect = "http://127.0.0.1:\(port)"
        var u = URLComponents(url: GoogleAuth.authURL, resolvingAgainstBaseURL: false)!
        u.queryItems = [
            .init(name: "client_id", value: c.id), .init(name: "redirect_uri", value: redirect), .init(name: "response_type", value: "code"),
            .init(name: "scope", value: "openid email " + GoogleAuth.scope), .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"), .init(name: "state", value: state),
            .init(name: "access_type", value: "offline"), .init(name: "prompt", value: "consent select_account"),
        ]
        lastSignInPage = u.url
        open(u.url!)
        let answer = try await listener.answer(timeout: timeout)
        guard answer["state"] == state else { throw SignInError.failed("the reply didn't match") }
        if let e = answer["error"] { throw e == "access_denied" ? SignInError.denied : SignInError.failed(e) }
        guard let code = answer["code"] else { throw SignInError.failed("no code") }
        let reply = try await post(GoogleAuth.tokenURL, ["client_id": c.id, "client_secret": c.secret, "code": code, "code_verifier": verifier,
                                                         "redirect_uri": redirect, "grant_type": "authorization_code"])
        guard (reply["scope"] as? String ?? "").split(separator: " ").contains(Substring(GoogleAuth.scope)) else {
            if let t = reply["access_token"] as? String { _ = try? await post(GoogleAuth.revokeURL, ["token": t]) }
            throw SignInError.noDrivePermission
        }
        guard let rt = reply["refresh_token"] as? String, let at = reply["access_token"] as? String else { throw SignInError.failed("no token") }
        let mail = (reply["id_token"] as? String).flatMap(GoogleAuth.email) ?? "your Google account"
        store.save(token: rt, email: mail)
        lock.withLock {
            refresh = rt
            access = (at, Date().addingTimeInterval(Double(reply["expires_in"] as? Int ?? 3600)))
            email = mail
            expired = false
        }
        onChange?()
    }

    /// Saves the person's own client. A different client means a fresh sign-in.
    func setClient(_ c: GoogleClient) async {
        let clean = GoogleClient(id: c.id.trimmingCharacters(in: .whitespacesAndNewlines), secret: c.secret.trimmingCharacters(in: .whitespacesAndNewlines))
        if client != clean, isSignedIn { await signOut() }
        clientStore.save(token: clean.secret, email: clean.id)
        lock.withLock { savedClient = clean }
        onChange?()
    }

    func removeClient() async {
        await signOut()
        clientStore.remove()
        lock.withLock { savedClient = nil; expired = false }
        onChange?()
    }

    /// The sign-in page, to open again if the browser tab was closed.
    private(set) var lastSignInPage: URL?

    func signOut() async {
        let r = lock.withLock { () -> String? in
            defer { refresh = nil; access = nil; email = nil; expired = false }
            return refresh
        }
        store.remove()
        onChange?()
        // Tell Google too, so that the permission disappears from the Google account.
        if let r = r { _ = try? await post(GoogleAuth.revokeURL, ["token": r]) }
    }

    private func post(_ url: URL, _ form: [String: String]) async throws -> [String: Any] {
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var c = URLComponents()
        c.queryItems = form.sorted { $0.key < $1.key }.map { .init(name: $0.key, value: $0.value) }
        r.httpBody = Data((c.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        guard url.host == "oauth2.googleapis.com" else { throw SignInError.failed("unexpected address") }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: r) } catch { throw SignInError.failed("couldn't reach Google") }
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard let h = response as? HTTPURLResponse, (200...299).contains(h.statusCode) else {
            throw SignInError.failed(json["error"] as? String ?? "Google answered \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        return json
    }

    static func random(_ bytes: Int) -> String {
        var d = Data(count: bytes)
        _ = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        return d.base64URL
    }

    /// Reads the email from Google's ID token. It came straight from Google over https, and is only shown, not trusted.
    static func email(_ idToken: String) -> String? {
        let parts = idToken.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        guard let d = Data(base64Encoded: b), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return j["email"] as? String
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// A one-off web address on this Mac only, where the browser comes back after signing in.
private final class LoopbackListener: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "sign-in")
    private var waiting: CheckedContinuation<[String: String], Error>?
    private var result: Result<[String: String], Error>?
    private var started = false

    init() throws {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: p)
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<UInt16, Error>) in
            listener.stateUpdateHandler = { [weak self] s in
                guard let self = self, !self.started else { return }
                switch s {
                case .ready: self.started = true; c.resume(returning: self.listener.port?.rawValue ?? 0)
                case .failed(let e): self.started = true; c.resume(throwing: SignInError.failed(e.localizedDescription))
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] conn in self?.serve(conn) }
            listener.start(queue: queue)
        }
    }

    private func serve(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
            guard let self = self else { return }
            let head = String(decoding: data ?? Data(), as: UTF8.self).split(separator: "\r\n").first ?? ""
            let target = head.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let q = URLComponents(string: "http://127.0.0.1" + target)
            let items = Dictionary((q?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            let isAnswer = q?.path == "/" && (items["code"] != nil || items["error"] != nil)
            let ok = items["code"] != nil
            let body = isAnswer ? """
                <!doctype html><meta charset="utf-8"><title>SwiftD</title><body style="font:16px -apple-system;text-align:center;margin-top:20vh">
                <h2>\(ok ? "You're signed in to SwiftD" : "Sign-in didn't finish")</h2><p>You can close this tab and go back to SwiftD.</p>
                """ : "Not found"
            let reply = "HTTP/1.1 \(isAnswer ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            conn.send(content: Data(reply.utf8), completion: .contentProcessed { _ in conn.cancel() })
            if isAnswer { self.finish(.success(items)) }
        }
    }

    private func finish(_ r: Result<[String: String], Error>) {
        if let w = waiting { waiting = nil; w.resume(with: r) } else if result == nil { result = r }
    }

    func answer(timeout: Double) async throws -> [String: String] {
        let timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1e9))
            self?.queue.async { self?.finish(.failure(SignInError.timedOut)) }
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                queue.async {
                    if let r = self.result { self.result = nil; c.resume(with: r) } else { self.waiting = c }
                }
            }
        } onCancel: { [weak self] in self?.queue.async { self?.finish(.failure(SignInError.cancelled)) } }
    }

    func stop() { listener.cancel() }
}
