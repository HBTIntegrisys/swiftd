import SwiftUI
import UniformTypeIdentifiers

struct LogView: View {
    @ObservedObject var log: AppLog
    @State private var problemsOnly = false
    @State private var search = ""
    @State private var message = ""

    private var shown: [LogEntry] {
        log.entries.filter { (!problemsOnly || $0.level != .info) && (search.isEmpty || $0.message.localizedCaseInsensitiveContains(search) || AppLog.line($0).contains(search)) }
    }

    var body: some View {
        let shown = shown
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("Show", selection: $problemsOnly) {
                    Text("  All  ").tag(false)
                    Text("  Problems only  ").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                TextField("Search", text: $search, prompt: Text("Search")).labelsHidden().textFieldStyle(.roundedBorder)
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            Divider()
            if shown.isEmpty {
                Text(log.entries.isEmpty ? "Entries appear here as you use SwiftD" : "No matching entries")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list(shown)
            }
            Divider()
            HStack(spacing: 10) {
                Menu {
                    Button("Text file (.txt)") { export(shown, csv: false) }
                    Button("CSV file (.csv)") { export(shown, csv: true) }
                } label: { Text("Export") }
                    .menuStyle(.button).buttonStyle(.borderedProminent).fixedSize()
                    .disabled(shown.isEmpty)
                PaddedButton("Copy all") { copy(shown) }.disabled(shown.isEmpty)
                PaddedButton("Show in Finder") { NSWorkspace.shared.open(log.directory) }
                Text(message).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                Text(shown.count == 1 ? "1 entry" : "\(shown.count) entries").foregroundStyle(.secondary).monospacedDigit()
            }
            .fixedSize(horizontal: false, vertical: true)
            .controlSize(.large)
            .padding(.horizontal, 18).padding(.vertical, 12)
        }
        .frame(minWidth: 600, minHeight: 320)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func list(_ shown: [LogEntry]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { e in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(AppLog.dayFormat.string(from: e.date) + " " + AppLog.timeFormat.string(from: e.date)).foregroundStyle(.secondary)
                            Text(e.level.rawValue).foregroundStyle(color(e.level)).frame(width: 56, alignment: .leading)
                            Text(e.message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .font(.system(.callout, design: .monospaced))
                        .padding(.horizontal, 18).padding(.vertical, 3)
                    }
                }
                .padding(.vertical, 8)
            }
            // Newest entries are at the bottom, so start there and keep up with them.
            .task { try? await Task.sleep(nanoseconds: 50_000_000); if let last = shown.last { proxy.scrollTo(last.id, anchor: .bottom) } }
            .onChange(of: shown.last?.id) { id in if let id = id { proxy.scrollTo(id, anchor: .bottom) } }
        }
    }

    private func color(_ l: LogEntry.Level) -> Color { l == .error ? .red : l == .warning ? .orange : .secondary }

    private func copy(_ shown: [LogEntry]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(AppLog.text(shown), forType: .string)
        message = "Copied"
    }

    private func export(_ shown: [LogEntry], csv: Bool) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [csv ? .commaSeparatedText : .plainText]
        panel.nameFieldStringValue = "SwiftD-log-\(AppLog.dayFormat.string(from: Date())).\(csv ? "csv" : "txt")"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data((csv ? AppLog.csv(shown) : AppLog.text(shown)).utf8).write(to: url, options: .atomic)
            message = "Exported \(shown.count == 1 ? "1 entry" : "\(shown.count) entries")"
        } catch { message = "Couldn't export: \(error.localizedDescription)" }
    }
}
