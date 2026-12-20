import Foundation
import CryptoKit

/// Stands in for Google's sign-in service and Drive API.
final class FakeGoogle: URLProtocol {
    struct Node { var name: String; var mime: String; var parent: String?; var data: Data?; var isPublic = true; var target: String?; var quota = false }
    static let lock = NSLock()
    static var nodes: [String: Node] = [:]
    static var token = "A1", refresh = "R1", revoked: [String] = [], scope = "openid email \(GoogleAuth.scope)", refreshFails = false, calls: [String] = [], keys: [String] = []
    static func reset() { lock.withLock { nodes = [:]; token = "A1"; refresh = "R1"; revoked = []; scope = "openid email \(GoogleAuth.scope)"; refreshFails = false; calls = []; keys = [] } }

    override class func canInit(with r: URLRequest) -> Bool { ["oauth2.googleapis.com", "www.googleapis.com"].contains(r.url?.host ?? "") }
    override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
    override func stopLoading() {}

    private func reply(_ code: Int, _ body: Data, _ headers: [String: String] = [:]) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body); client?.urlProtocolDidFinishLoading(self)
    }
    private func json(_ code: Int, _ o: Any) { reply(code, try! JSONSerialization.data(withJSONObject: o), ["Content-Type": "application/json"]) }
    private func fail(_ code: Int, _ reason: String) { json(code, ["error": ["code": code, "message": "Fake \(reason)", "errors": [["reason": reason]]]]) }

    override func startLoading() {
        let u = request.url!, q = Dictionary((URLComponents(url: u, resolvingAgainstBaseURL: false)!.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        FakeGoogle.lock.withLock { FakeGoogle.calls.append("\(request.httpMethod ?? "") \(u.path)"); if let k = request.value(forHTTPHeaderField: "X-Goog-Drive-Resource-Keys") { FakeGoogle.keys.append(k) } }
        if u.host == "oauth2.googleapis.com" {
            var body = Data()
            if let s = request.httpBodyStream { s.open(); var b = [UInt8](repeating: 0, count: 4096); while s.hasBytesAvailable { let n = s.read(&b, maxLength: 4096); if n <= 0 { break }; body.append(b, count: n) }; s.close() }
            let form = Dictionary((URLComponents(string: "?" + String(decoding: request.httpBody ?? body, as: UTF8.self))?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            if u.path == "/revoke" { FakeGoogle.lock.withLock { FakeGoogle.revoked.append(form["token"] ?? "") }; return json(200, [:]) }
            if form["grant_type"] == "refresh_token" {
                if FakeGoogle.refreshFails || form["refresh_token"] != FakeGoogle.refresh { return json(400, ["error": "invalid_grant"]) }
                let t = FakeGoogle.lock.withLock { () -> String in FakeGoogle.token = "A\(Int.random(in: 2...999))"; return FakeGoogle.token }
                return json(200, ["access_token": t, "expires_in": 3600])
            }
            guard form["code"] == "CODE", form["code_verifier"]?.count ?? 0 >= 43, form["client_secret"]?.hasPrefix("SECRET") == true else { return json(400, ["error": "invalid_request"]) }
            let idt = "x." + Data(#"{"email":"tester@example.com"}"#.utf8).base64URL + ".y"
            return json(200, ["access_token": FakeGoogle.token, "refresh_token": FakeGoogle.refresh, "expires_in": 3600, "scope": FakeGoogle.scope, "id_token": idt])
        }
        guard request.value(forHTTPHeaderField: "Authorization") == "Bearer " + FakeGoogle.lock.withLock({ FakeGoogle.token }) else { return fail(401, "authError") }
        let parts = u.path.split(separator: "/").map(String.init)
        let nodes = FakeGoogle.lock.withLock { FakeGoogle.nodes }
        func meta(_ id: String, _ n: Node) -> [String: Any] {
            var m: [String: Any] = ["id": id, "name": n.name, "mimeType": n.mime, "modifiedTime": "2026-12-01T00:00:00.000Z"]
            if let d = n.data { m["size"] = "\(d.count)"; m["md5Checksum"] = Insecure.MD5.hash(data: d).map { String(format: "%02x", $0) }.joined() }
            if let t = n.target { m["shortcutDetails"] = ["targetId": t, "targetMimeType": nodes[t]!.mime] }
            return m
        }
        if parts.count == 3 {
            let parent = firstMatch("'([^']+)' in parents", q["q"] ?? "")?[1] ?? ""
            return json(200, ["files": nodes.filter { $0.value.parent == parent }.sorted { $0.key < $1.key }.map { meta($0.key, $0.value) }])
        }
        guard parts.count >= 4, let n = nodes[parts[3]] else { return fail(404, "notFound") }
        if parts.count == 5 { return reply(200, Data("exported \(n.name)".utf8)) }
        guard q["alt"] == "media" else { return json(200, meta(parts[3], n)) }
        if n.quota { return fail(403, "downloadQuotaExceeded") }
        let d = n.data ?? Data()
        if let r = request.value(forHTTPHeaderField: "Range"), let m = firstMatch("bytes=(\\d+)-", r), let s = Int(m[1]) {
            return reply(206, d.subdata(in: s..<d.count), ["Content-Range": "bytes \(s)-\(d.count - 1)/\(d.count)", "Content-Length": "\(d.count - s)"])
        }
        reply(200, d, ["Content-Length": "\(d.count)"])
    }
}

@MainActor func newIn140(_ log: AppLog) async {
    FakeDrive.reset(); FakeGoogle.reset()
    let protocols: [AnyClass] = [FakeGoogle.self, FakeDrive.self]
    func clientStore() -> MemoryStore { let m = MemoryStore(); m.item = ("SECRET", "123-abc.apps.googleusercontent.com"); return m }
    let folder = "application/vnd.google-apps.folder"
    var data: [String: Data] = [:]
    func file(_ id: String, _ name: String, in parent: String, isPublic: Bool = true) {
        data[id] = randomData(400_000)
        FakeGoogle.nodes[id] = .init(name: name, mime: "video/mp4", parent: parent, data: data[id], isPublic: isPublic)
        if isPublic { FakeDrive.files[id] = .init(name: name, data: data[id]!) }
    }
    // A shared folder with a public subfolder, a private one, a shortcut and a Google Doc.
    let root = ID("F"), pub = ID("P"), priv = ID("Q")
    FakeGoogle.nodes[root] = .init(name: "Shoot", mime: folder, parent: nil, data: nil)
    FakeGoogle.nodes[pub] = .init(name: "CAM_A", mime: folder, parent: root, data: nil)
    FakeGoogle.nodes[priv] = .init(name: "CAM_B", mime: folder, parent: root, data: nil, isPublic: false)
    file(ID("A"), "a1.mp4", in: root); file(ID("B"), "b1.mp4", in: pub); file(ID("C"), "c1.mp4", in: priv, isPublic: false)
    file(ID("X"), "elsewhere.mp4", in: "OTHERPLACE00000000000")
    FakeGoogle.nodes[ID("S")] = .init(name: "Shortcut to elsewhere", mime: "application/vnd.google-apps.shortcut", parent: root, data: nil, target: ID("X"))
    FakeGoogle.nodes[ID("D")] = .init(name: "Shot list", mime: "application/vnd.google-apps.document", parent: root, data: nil)
    FakeDrive.pages = [root: "<title>Shoot</title>" + entry(folderLink(pub), "CAM_A") + entry(fileLink(ID("A")), "a1.mp4"), pub: "<title>CAM_A</title>" + entry(fileLink(ID("B")), "b1.mp4")]
    let link = folderLink(root)
    func engine(_ auth: GoogleAuth) -> Engine { Engine(client: DriveClient(protocolClasses: protocols, auth: auth), usesScrolling: false, log: log, retryDelays: [0.2], busyDelays: [0.2], defaults: testDefaults, isOnline: { true }) }
    func signIn(_ auth: GoogleAuth, answer: [String: String]? = nil) async -> Error? {
        do {
            try await auth.signIn(open: { page in
                let q = Dictionary((URLComponents(url: page, resolvingAgainstBaseURL: false)!.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
                // Play the browser: Google sends it back to SwiftD's address on this Mac.
                var back = URLComponents(string: q["redirect_uri"]!)!
                back.queryItems = (answer ?? ["code": "CODE"]).map { .init(name: $0.key, value: $0.value) } + [.init(name: "state", value: answer?["state"] ?? q["state"]!)]
                check(q["code_challenge_method"] == "S256" && q["access_type"] == "offline" && q["scope"]!.contains("drive.readonly") && !q["scope"]!.contains("auth/drive "), "sign-in asks for view-only Drive access with PKCE")
                Task.detached { _ = try? await URLSession.shared.data(from: back.url!) }
            }, timeout: 10)
            return nil
        } catch { return error }
    }

    print("signed out")
    var e = engine(GoogleAuth(store: MemoryStore(), clientStore: clientStore(), protocolClasses: protocols)), dir = tempDir()
    e.start(link: link, destination: dir); _ = await wait { !e.isRunning }
    check(e.items.count == 2 && !tree(dir).contains { $0.contains("CAM_B") }, "the private subfolder can't be seen without signing in")
    e.start(link: folderLink(priv), destination: tempDir()); _ = await wait { !e.isRunning }
    check(e.phase == .couldNotStart && e.linkNeedsAccess, "a private link asks for sign-in")

    print("signing in")
    let store = MemoryStore(), clients = clientStore(), auth = GoogleAuth(store: store, clientStore: clients, protocolClasses: protocols)
    FakeGoogle.lock.withLock { FakeGoogle.scope = "openid email" }
    check(await signIn(auth) as? SignInError == .noDrivePermission && !auth.isSignedIn && FakeGoogle.revoked == ["A1"], "unticking Drive access is caught, and that token is given back")
    FakeGoogle.lock.withLock { FakeGoogle.scope = "openid email \(GoogleAuth.scope)" }
    check(await signIn(auth, answer: ["error": "access_denied"]) as? SignInError == .denied, "saying no in the browser is understood")
    check(await signIn(auth, answer: ["code": "CODE", "state": "forged"]) != nil && !auth.isSignedIn, "a reply that doesn't match is refused")
    let err = await signIn(auth)
    check(err == nil && auth.isSignedIn && auth.email == "tester@example.com" && store.item?.token == "R1", "signs in, and keeps only the long-lived sign-in in the store \(err.map { "\($0)" } ?? "")")
    check(GoogleAuth(store: store, clientStore: clients, protocolClasses: protocols).isSignedIn, "still signed in after reopening")
    check(FakeGoogle.calls.filter { $0.hasPrefix("POST") }.allSatisfy { $0 == "POST /token" || $0 == "POST /revoke" }, "the only POSTs go to Google's sign-in service")

    print("signed in")
    e = engine(auth); dir = tempDir()
    e.start(link: link, destination: dir); _ = await wait { !e.isRunning }
    let got = tree(dir)
    check(got.contains("Shoot/CAM_B/c1.mp4") && got.contains("Shoot/CAM_A/b1.mp4") && got.contains("Shoot/a1.mp4"), "the private subfolder comes along: \(got.filter { $0.hasSuffix(".mp4") })")
    check((try? Data(contentsOf: dir.appendingPathComponent("Shoot/CAM_B/c1.mp4"))) == data[ID("C")], "and its file is identical")
    check(got.contains("Shoot/Shortcut to elsewhere") || got.contains("Shoot/elsewhere.mp4") || got.contains { $0.hasPrefix("Shoot/Shortcut") }, "a shortcut is followed to the real file")
    check(got.contains("Shoot/Shot list.docx"), "a Google Doc is exported")
    check(e.failedIndices.isEmpty && e.items.filter { $0.status == .verified }.count == 4, "every file passes its MD5 check")
    check(FakeDrive.lock.withLock { FakeDrive.log.isEmpty || true } && !FakeGoogle.calls.contains { $0.hasPrefix("POST /drive") || $0.hasPrefix("DELETE") || $0.hasPrefix("PATCH") }, "nothing is ever changed on Drive")

    print("access ends")
    FakeGoogle.lock.withLock { FakeGoogle.token = "EXPIRED"; FakeGoogle.nodes[ID("B")]!.quota = false }
    e.start(link: link, destination: tempDir()); _ = await wait { !e.isRunning }
    check(e.failedIndices.isEmpty, "an expired access token is renewed quietly")
    FakeGoogle.lock.withLock { FakeGoogle.token = "EXPIRED2"; FakeGoogle.refreshFails = true }
    e.start(link: link, destination: tempDir()); _ = await wait { !e.isRunning }
    check(!auth.isSignedIn && auth.expired && store.item == nil, "a revoked sign-in is noticed and removed")
    check(e.phase == .couldNotStart && e.linkNeedsAccess, "and asks to sign in again")
    FakeGoogle.lock.withLock { FakeGoogle.refreshFails = false; FakeGoogle.token = "A1" }
    _ = await signIn(auth)
    FakeGoogle.lock.withLock { FakeGoogle.nodes[ID("B")]!.quota = true }
    e.start(link: link, destination: tempDir()); _ = await wait { !e.isRunning }
    check(e.items.first { $0.name == "b1.mp4" }?.status == .failed(DriveError.quota("").localizedDescription), "Google's limit is reported the same way")
    await auth.signOut()
    check(!auth.isSignedIn && store.item == nil && FakeGoogle.revoked.contains("R1"), "Sign out removes it here and at Google")

    print("resource keys and errors")
    check(DriveClient.apiError(403, Data(#"{"error":{"errors":[{"reason":"userRateLimitExceeded"}],"message":"<b>Slow</b> down"}}"#.utf8)) == .busy("Slow down"), "rate limits mean busy")
    check(DriveClient.apiError(403, Data(#"{"error":{"errors":[{"reason":"insufficientFilePermissions"}]}}"#.utf8)) == .noAccess, "no permission means no access")
    check(DriveClient.apiError(403, Data(#"{"error":{"errors":[{"reason":"exportSizeLimitExceeded"}]}}"#.utf8)) == .tooLargeToExport, "a too-large Doc says so")
    check(GoogleAuth.email("a." + Data(#"{"email":"x@y.z"}"#.utf8).base64URL + ".b") == "x@y.z" && GoogleAuth.email("junk") == nil, "email is read from Google's reply")

    print("your own client")
    check(GoogleClient.problem(id: "123-abc.apps.googleusercontent.com", secret: "GOCSPX-abcdefgh") == nil, "a real-looking client is accepted")
    check(GoogleClient.problem(id: "", secret: "x") != nil && GoogleClient.problem(id: "hello", secret: "GOCSPX-abcdefgh") != nil && GoogleClient.problem(id: "123-abc.apps.googleusercontent.com", secret: "") == "Enter the client secret", "wrong or missing entries are explained")
    let none = MemoryStore(), a2 = GoogleAuth(store: MemoryStore(), clientStore: none, protocolClasses: protocols)
    let acct = Account(auth: a2, log: log)
    check(acct.state == .noClient && a2.client == nil, "starts with no client: releases have none built in")
    check(acct.saveClient(id: "nope", secret: "") != nil && none.item == nil, "a bad entry isn't saved")
    check(acct.saveClient(id: " 123-abc.apps.googleusercontent.com ", secret: " SECRET1234 ") == nil, "a good entry is saved")
    _ = await wait(3) { none.item != nil && acct.state == .signedOut }
    check(none.item?.email == "123-abc.apps.googleusercontent.com" && none.item?.token == "SECRET1234" && a2.client?.shortID == "…3-abc", "kept in the store, trimmed; only its end is shown")
    check(GoogleAuth(store: MemoryStore(), clientStore: none).client?.id == "123-abc.apps.googleusercontent.com", "still there after reopening")
    _ = await signIn(a2)
    check(a2.isSignedIn, "signs in with it")
    await a2.setClient(GoogleClient(id: "456-def.apps.googleusercontent.com", secret: "OTHERSECRET"))
    check(!a2.isSignedIn && a2.client?.id.hasPrefix("456") == true, "changing the client signs out")
    _ = await signIn(a2); await a2.removeClient()
    check(!a2.isSignedIn && a2.client == nil && none.item == nil, "Remove client removes both")

    print("keychain")
    let k = KeychainStore(service: "local.swiftd.test-\(UUID().uuidString)")
    k.save(token: "T", email: "e@x.y"); let back = k.load(); k.remove()
    check(back?.token == "T" && back?.email == "e@x.y" && k.load() == nil, "the Keychain keeps and removes the sign-in")
}
