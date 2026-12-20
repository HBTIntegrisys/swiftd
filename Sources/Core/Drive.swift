import Foundation

/// What a Drive link points to. Google-native files have no bytes of their own and must be exported.
enum DriveKind: String {
    case file, folder, unknown
    case document, spreadsheets, presentation, drawings

    var exportFormat: String? {
        switch self {
        case .document: return "docx"
        case .spreadsheets: return "xlsx"
        case .presentation: return "pptx"
        case .drawings: return "png"
        default: return nil
        }
    }
}

struct DriveRef: Equatable {
    var kind: DriveKind
    var id: String
    var key: String?
}

enum DriveError: LocalizedError, Equatable {
    case badLink
    case noAccess
    /// Google refuses this file for now; the text is what Google said.
    case quota(String)
    /// Google wants fewer requests; the text is what Google said.
    case busy(String)
    case notDownloadable
    case unsupported
    case listing
    case blocked(String)
    case http(Int)
    case disk(String)
    case tooBig(need: Int64, free: Int64)
    case interrupted
    case signedOut
    case tooLargeToExport

    var errorDescription: String? {
        switch self {
        case .badLink: return "That isn't a Google Drive file or folder link."
        case .noAccess: return "No access. The owner needs to share it as \"Anyone with the link\", or it no longer exists."
        case .quota: return "Google's limit for this file. Try again later, up to 24 hours."
        case .busy: return "Google is busy"
        case .notDownloadable: return "Can't be downloaded. The owner may have turned off downloads."
        case .unsupported: return "This type of Google file can't be downloaded."
        case .listing: return "Couldn't read the folder list. Try again."
        case .blocked(let what): return "Blocked an unexpected request to \(what)."
        case .http(let code): return "Google returned an error (\(code)). Try again."
        case .disk(let why): return "Couldn't save: \(why)"
        case .tooBig(let need, let free):
            return "Not enough space: \(formatBytes(need)) needed, \(formatBytes(free)) free."
        case .interrupted: return "Connection lost"
        case .signedOut: return "Sign in again to download this."
        case .tooLargeToExport: return "Too large for Google to export. Open it in Google and download it there."
        }
    }

    var isBusy: Bool { if case .busy = self { return true } else { return false } }

    /// Google's own words, for the log.
    var reply: String {
        switch self {
        case .quota(let t), .busy(let t): return t.isEmpty ? "" : "Google said: \(t)"
        default: return ""
        }
    }

    /// Works out why Google sent a page instead of what was asked for.
    static func refusal(_ status: Int, _ page: String) -> DriveError? {
        let text = plainText(page)
        func says(_ p: String) -> Bool { firstMatch(p, text, .caseInsensitive) != nil }
        if status == 429 || status == 503 || says("unusual traffic|automated quer|rate limit|too many requests") { return .busy(String(text.prefix(200))) }
        if says("quota exceeded|download quota|too many users have (viewed|downloaded)|bandwidth.{0,20}exceeded") { return .quota(String(text.prefix(200))) }
        switch status {
        case 200...299: return nil
        case 401, 403, 404, 410: return .noAccess
        default: return .http(status)
        }
    }

    /// Worth another automatic try, unlike a missing or forbidden file.
    var isTemporary: Bool {
        switch self {
        case .interrupted, .busy: return true
        case .http(let code): return code >= 500 || code == 429 || code == 408
        default: return false
        }
    }
}

func formatBytes(_ n: Int64) -> String {
    if n < 1024 { return "\(n) B" }
    var v = Double(n) / 1024
    for unit in ["KB", "MB"] {
        if v < 1024 { return String(format: "%.1f %@", v, unit) }
        v /= 1024
    }
    return String(format: v < 100 ? "%.1f GB" : "%.0f GB", v)
}

/// 1:24, or 1:04:09 after an hour.
func formatTime(_ seconds: Double) -> String {
    let s = Int(seconds), h = s / 3600
    return h > 0 ? String(format: "%d:%02d:%02d", h, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

func firstMatch(_ pattern: String, _ text: String, _ options: NSRegularExpression.Options = []) -> [String]? {
    allMatches(pattern, text, options, limit: 1).first
}

func allMatches(_ pattern: String, _ text: String, _ options: NSRegularExpression.Options = [], limit: Int = .max) -> [[String]] {
    guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
    var out: [[String]] = []
    re.enumerateMatches(in: text, range: NSRange(text.startIndex..., in: text)) { m, _, stop in
        guard let m = m else { return }
        out.append((0..<m.numberOfRanges).map { i in
            Range(m.range(at: i), in: text).map { String(text[$0]) } ?? ""
        })
        if out.count >= limit { stop.pointee = true }
    }
    return out
}

func unescapeHTML(_ s: String) -> String {
    guard s.contains("&") else { return s }
    var out = s
    for m in allMatches("&#(x?)([0-9A-Fa-f]+);", s) {
        if let n = UInt32(m[2], radix: m[1].isEmpty ? 10 : 16), let u = Unicode.Scalar(n) {
            out = out.replacingOccurrences(of: m[0], with: String(Character(u)))
        }
    }
    for (name, char) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&nbsp;", " "), ("&amp;", "&")] {
        out = out.replacingOccurrences(of: name, with: char)
    }
    return out
}

func parseLink(_ raw: String) throws -> DriveRef {
    let link = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let c = URLComponents(string: link.contains("://") ? link : "https://" + link),
          let host = c.host?.lowercased(),
          ["drive.google.com", "docs.google.com", "drive.usercontent.google.com"].contains(host)
    else { throw DriveError.badLink }
    let query = Dictionary((c.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
    let key = query["resourcekey"].flatMap { $0.isEmpty ? nil : $0 }
    let id = "([A-Za-z0-9_-]{10,})"
    if let m = firstMatch("/folders/" + id, c.path) { return DriveRef(kind: .folder, id: m[1], key: key) }
    if let m = firstMatch("/(file|document|spreadsheets|presentation|drawings)/(?:u/\\d+/)?d/" + id, c.path) {
        return DriveRef(kind: DriveKind(rawValue: m[1])!, id: m[2], key: key)
    }
    if let q = query["id"], firstMatch("^" + id + "$", q) != nil {
        return DriveRef(kind: c.path.lowercased().contains("folderview") ? .folder : .unknown, id: q, key: key)
    }
    throw DriveError.badLink
}

/// Names come from whoever shared the file, so keep them inside the destination.
func safeName(_ name: String) -> String {
    var s = String(name.unicodeScalars.map { u -> Character in
        u.value < 32 || u.value == 127 || "/\\:*?\"<>|".unicodeScalars.contains(u) ? "_" : Character(u)
    }).precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespaces)
    while s.hasPrefix(".") { s.removeFirst() }
    while s.hasSuffix(".") || s.hasSuffix(" ") { s.removeLast() }
    if s.isEmpty { s = "untitled" }
    let ns = s as NSString
    var ext = ns.pathExtension, stem = ns.deletingPathExtension
    if ext.utf8.count > 20 { stem = s; ext = "" }
    while stem.utf8.count > 200 { stem.removeLast() }
    return ext.isEmpty ? stem : stem + "." + ext
}

/// Never overwrite: report.pdf becomes "report (1).pdf".
func freeURL(_ url: URL, isFolder: Bool = false) -> URL {
    let dir = url.deletingLastPathComponent(), name = url.lastPathComponent as NSString
    let ext = isFolder ? "" : name.pathExtension
    let stem = isFolder ? name as String : name.deletingPathExtension
    var candidate = url, n = 1
    while FileManager.default.fileExists(atPath: candidate.path) {
        candidate = dir.appendingPathComponent(ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)")
        n += 1
    }
    return candidate
}

/// CRC-32C, the checksum Drive publishes for each stored file.
struct CRC32C {
    private static let tables: [UInt32] = {
        var t = [UInt32](repeating: 0, count: 8 * 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 { c = c & 1 == 1 ? (c >> 1) ^ 0x82F63B78 : c >> 1 }
            t[i] = c
        }
        for i in 0..<256 { for k in 1..<8 { let p = t[(k - 1) * 256 + i]; t[k * 256 + i] = (p >> 8) ^ t[Int(p & 255)] } }
        return t
    }()
    private var crc: UInt32 = .max

    mutating func update(_ data: Data) {
        var c = crc
        CRC32C.tables.withUnsafeBufferPointer { t in
            data.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
                var i = 0
                let n = p.count
                while i + 8 <= n {
                    let lo = UInt32(littleEndian: p.loadUnaligned(fromByteOffset: i, as: UInt32.self)) ^ c
                    let hi = UInt32(littleEndian: p.loadUnaligned(fromByteOffset: i + 4, as: UInt32.self))
                    let a = t[1792 + Int(lo & 255)] ^ t[1536 + Int((lo >> 8) & 255)]
                    let b = t[1280 + Int((lo >> 16) & 255)] ^ t[1024 + Int(lo >> 24)]
                    let d = t[768 + Int(hi & 255)] ^ t[512 + Int((hi >> 8) & 255)]
                    let e = t[256 + Int((hi >> 16) & 255)] ^ t[Int(hi >> 24)]
                    c = a ^ b ^ d ^ e
                    i += 8
                }
                while i < n { c = (c >> 8) ^ t[Int((c ^ UInt32(p[i])) & 255)]; i += 1 }
            }
        }
        crc = c
    }

    /// Base64 of the big-endian value, as Google writes it.
    var base64: String { withUnsafeBytes(of: (~crc).bigEndian) { Data($0).base64EncodedString() } }
}

func plainText(_ html: String) -> String {
    var t = html
    for p in ["(?is)<(style|script)[^>]*>.*?</\\1>", "<[^>]+>"] { t = t.replacingOccurrences(of: p, with: " ", options: .regularExpression) }
    t = unescapeHTML(t).replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    // Long codes could be file IDs, which must not reach the log.
    return t.replacingOccurrences(of: "[A-Za-z0-9_-]{20,}", with: "…", options: .regularExpression).trimmingCharacters(in: .whitespaces)
}
