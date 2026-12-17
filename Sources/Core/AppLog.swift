import Foundation

struct LogEntry: Identifiable, Equatable {
    enum Level: String { case info = "Info", warning = "Warning", error = "Error" }
    let id = UUID()
    var date: Date
    var level: Level
    var message: String
    static func == (a: LogEntry, b: LogEntry) -> Bool { a.id == b.id }
}

/// Keeps a plain text log, one file a day, in Application Support. Never give it a whole Drive link:
/// anyone who has one can open the files.
@MainActor
final class AppLog: ObservableObject {
    static let shared = AppLog(directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("SwiftD/Logs", isDirectory: true))

    static let daysKept = 14
    private static let mostShown = 20_000

    @Published private(set) var entries: [LogEntry] = []
    let directory: URL
    private var handle: FileHandle?
    private var day = ""

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }
    private static let stamp = formatter("yyyy-MM-dd HH:mm:ss")
    static let dayFormat = formatter("yyyy-MM-dd")
    static let timeFormat = formatter("HH:mm:ss")

    init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        removeOld()
        for file in files() {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            entries += text.split(separator: "\n").compactMap(AppLog.parse)
        }
        entries = entries.suffix(AppLog.mostShown)
    }

    func info(_ m: String) { add(.info, m) }
    func warning(_ m: String) { add(.warning, m) }
    func error(_ m: String) { add(.error, m) }

    private func add(_ level: LogEntry.Level, _ message: String) {
        // File names come from strangers, so keep each entry to one line.
        let clean = message.components(separatedBy: .controlCharacters).joined(separator: " ")
        let entry = LogEntry(date: Date(), level: level, message: clean)
        entries.append(entry)
        if entries.count > AppLog.mostShown + 1000 { entries.removeFirst(1000) }
        let today = AppLog.dayFormat.string(from: entry.date)
        if today != day || handle == nil { open(today) }
        try? handle?.write(contentsOf: Data((AppLog.line(entry) + "\n").utf8))
    }

    private func open(_ today: String) {
        try? handle?.close()
        day = today
        removeOld()
        let url = directory.appendingPathComponent("SwiftD-\(today).log")
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
    }

    private func files() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { firstMatch("^SwiftD-\\d{4}-\\d{2}-\\d{2}\\.log$", $0.lastPathComponent) != nil }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func removeOld() {
        let oldest = "SwiftD-" + AppLog.dayFormat.string(from: Date().addingTimeInterval(-Double(AppLog.daysKept - 1) * 86400)) + ".log"
        for f in files() where f.lastPathComponent < oldest { try? FileManager.default.removeItem(at: f) }
    }

    static func line(_ e: LogEntry) -> String { "\(stamp.string(from: e.date))\t\(e.level.rawValue)\t\(e.message)" }

    private static func parse(_ line: Substring) -> LogEntry? {
        let p = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
        guard p.count == 3, let date = stamp.date(from: String(p[0])), let level = LogEntry.Level(rawValue: String(p[1])) else { return nil }
        return LogEntry(date: date, level: level, message: String(p[2]))
    }

    static func text(_ entries: [LogEntry]) -> String { entries.map { line($0) + "\n" }.joined() }

    static func csv(_ entries: [LogEntry]) -> String {
        func cell(_ s: String) -> String {
            // A file named "=…" must stay text when the export is opened in Excel or Numbers.
            let safe = s.first.map { "=+-@".contains($0) } == true ? "'" + s : s
            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let rows = entries.map { [dayFormat.string(from: $0.date), timeFormat.string(from: $0.date), $0.level.rawValue, $0.message].map(cell).joined(separator: ",") }
        // The mark at the start tells Excel the file is UTF-8.
        return "\u{FEFF}" + (["Date,Time,Level,Message"] + rows).map { $0 + "\r\n" }.joined()
    }
}

/// Enough of a link to tell two downloads apart, but not enough to open it.
func shortLink(_ ref: DriveRef) -> String { "…" + ref.id.suffix(4) }

func shortPath(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }
