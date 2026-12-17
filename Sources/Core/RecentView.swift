import SwiftUI

extension RecentDownload {
    var look: (text: String, icon: String, color: Color) {
        switch state {
        case .unfinished: return ("\(files.count) of \(total) saved", "pause.circle.fill", .orange)
        case .finished: return (total == 1 ? "Saved" : "All \(total) saved", "checkmark.circle.fill", .green)
        case .missing: return ("Not found on this Mac", "exclamationmark.circle.fill", .red)
        }
    }

    var question: (title: String, text: String) {
        let left = total - files.count
        switch state {
        case .unfinished:
            let rest = left == 1 ? "the 1 that is left" : "the \(left) that are left"
            return ("Pick up where you left off?", files.isEmpty ? "Nothing was saved in full yet. SwiftD keeps what it has and downloads \(rest)."
                    : "\(files.count) of \(total) files \(files.count == 1 ? "is" : "are") already saved. SwiftD will download \(rest).")
        case .finished:
            return isFolder ? ("You already have \(total == 1 ? "this file" : "all \(total) files")", "SwiftD can look for files that are new or changed since then, and download only those.")
                : ("You already have this file", "SwiftD can check whether it has changed on Drive since then.")
        case .missing:
            return ("The saved files aren't there any more", "They were moved, renamed or deleted, or their disk isn't connected. SwiftD can download everything again.")
        }
    }
}

/// The list that opens from the arrow in the link field.
struct RecentMenu: View {
    @ObservedObject var recents: Recents
    var choose: (RecentDownload) -> Void

    private static let when: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if recents.items.isEmpty {
                Text("Your last \(Recents.most) downloads appear here").foregroundStyle(.secondary).padding(16)
            }
            ForEach(recents.items) { r in
                let look = r.look
                Button { choose(r) } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: look.icon).foregroundStyle(look.color).frame(width: 18)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(r.title).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 12)
                                Text(look.text).foregroundStyle(look.color).fixedSize()
                            }
                            HStack {
                                Text("Saved to \(folderTrail(r.destination))").lineLimit(1).truncationMode(.head)
                                Spacer(minLength: 12)
                                Text(RecentMenu.when.string(from: r.date)).fixedSize()
                            }
                            .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowStyle())
                Divider()
            }
            if !recents.items.isEmpty {
                Button { recents.clear() } label: {
                    Text("Clear recent downloads").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14).padding(.vertical, 10).contentShape(Rectangle())
                }
                .buttonStyle(RowStyle())
            }
        }
        .frame(width: 470)
    }

    private struct RowStyle: ButtonStyle {
        @State private var hovering = false
        func makeBody(configuration c: Configuration) -> some View {
            c.label.background(Color.primary.opacity(c.isPressed ? 0.14 : hovering ? 0.07 : 0)).onHover { hovering = $0 }
        }
    }
}

/// "Documents › Video Editing › projects"
func folderTrail(_ path: String) -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let parts = (path.hasPrefix(home + "/") ? String(path.dropFirst(home.count)) : path).split(separator: "/")
    return parts.isEmpty ? path : parts.joined(separator: " › ")
}
