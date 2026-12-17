import Foundation

/// What SwiftD needs to carry on with a download later.
struct RecentDownload: Codable, Identifiable, Equatable {
    struct File: Codable, Equatable {
        var id: String
        var path: [String]
        var name: String
        var size: Int64
        var crc32c: String?
        var modified: String?
        var checked: Bool
    }
    struct Part: Codable, Equatable {
        var id: String
        var path: [String]
        var file: String
        var size: Int64?
        var crc32c: String?
        var modified: String?
    }
    enum State: Equatable { case unfinished, finished, missing }

    var id = UUID()
    var link: String
    var driveID: String
    var title: String
    var destination: String
    /// The folder the files are in: the download's own folder, or the destination for a single file.
    var root: String
    var isFolder: Bool
    var limit: Int
    var date = Date()
    var elapsed: Double = 0
    var total: Int
    var files: [File] = []
    var parts: [Part] = []
    var isFinished = false

    var rootURL: URL { URL(fileURLWithPath: root, isDirectory: true) }
    func url(_ path: [String], _ name: String) -> URL { path.reduce(rootURL) { $0.appendingPathComponent($1) }.appendingPathComponent(name) }

    var state: State {
        let there = FileManager.default.fileExists(atPath: root) && (files.isEmpty || files.contains { FileManager.default.fileExists(atPath: url($0.path, $0.name).path) })
        if !there { return .missing }
        return isFinished ? .finished : .unfinished
    }

    static let partSuffix = ".swiftd-part"

    /// Removes this download's unfinished files. Only ever touches SwiftD's own hidden files.
    func removeParts() {
        for p in parts where p.file.hasPrefix(".") && p.file.hasSuffix(RecentDownload.partSuffix) && !p.file.contains("/") {
            try? FileManager.default.removeItem(at: url(p.path, p.file))
        }
    }
}

/// The last few downloads. The file holds full Drive links, so only this Mac account may read it.
@MainActor
final class Recents: ObservableObject {
    static let shared = Recents(file: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("SwiftD/Recent.json"))
    static let most = 3

    @Published private(set) var items: [RecentDownload] = []
    private let file: URL

    init(file: URL) {
        self.file = file
        if let d = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([RecentDownload].self, from: d) { items = Array(saved.prefix(Recents.most)) }
    }

    func match(_ link: String) -> RecentDownload? {
        guard let ref = try? parseLink(link) else { return nil }
        return items.first { $0.driveID == ref.id }
    }

    func save(_ r: RecentDownload) {
        var kept: [RecentDownload] = []
        for old in items where old.id != r.id {
            // One entry for each link; a fresh start replaces the earlier one.
            if old.driveID == r.driveID || kept.count == Recents.most - 1 { old.removeParts() } else { kept.append(old) }
        }
        items = [r] + kept
        write()
    }

    func clear() {
        items.forEach { $0.removeParts() }
        items = []
        write()
    }

    private func write() {
        guard let d = try? JSONEncoder().encode(items) else { return }
        let files = FileManager.default, temp = file.appendingPathExtension("new")
        try? files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Written beside the old one and then swapped, so a crash can't leave half a list.
        guard files.createFile(atPath: temp.path, contents: d, attributes: [.posixPermissions: 0o600]) else { return }
        if rename(temp.path, file.path) != 0 { try? files.removeItem(at: temp) }
    }
}
