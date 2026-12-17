import SwiftUI

struct ContentView: View {
    @ObservedObject var engine: Engine
    @ObservedObject var updater: Updater
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL
    @AppStorage("destination") private var destinationPath = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].path
    @State var link = ""
    @State private var linkError: String?
    @State private var follow = true

    private var destination: URL { URL(fileURLWithPath: destinationPath) }

    var body: some View {
        VStack(spacing: 0) {
            updateBar
            form.frame(maxWidth: .infinity, alignment: .leading).padding(18)
            Divider()
            BoosterView(engine: engine).padding(.horizontal, 18).padding(.vertical, 12)
            Divider()
            stepRows.padding(.horizontal, 18).padding(.vertical, 4)
            Divider()
            overall.padding(18)
            Divider()
            fileHeader
            Divider()
            fileList
        }
        .frame(minWidth: 600, minHeight: 660)
        .background(Color(nsColor: .windowBackgroundColor))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { openWindow(id: "logs") } label: { Text("Logs").padding(.horizontal, 6) }
                    .help("See what SwiftD has done, and any problems")
            }
        }
        .task { await updater.checkDaily() }
    }

    // MARK: Updates

    @ViewBuilder private var updateBar: some View {
        switch updater.state {
        case .idle, .checking: EmptyView()
        case .upToDate:
            bar("SwiftD \(updater.current) is the latest version.") { PaddedButton("OK") { updater.later() } }
        case .failed(let why):
            bar(why) { PaddedButton("OK") { updater.later() } }
        case .available(let r):
            bar(engine.isRunning ? "SwiftD \(r.version) is available. You can update when this download ends." : "SwiftD \(r.version) is available. You have \(updater.current).") {
                PaddedButton("What's new") { openURL(r.page) }
                PaddedButton("Later") { updater.later() }
                if !engine.isRunning {
                    PaddedButton("Update") { Task { if await updater.install() { updater.restart() } } }.buttonStyle(.borderedProminent)
                }
            }
        case .installing(let r, let f):
            bar("Downloading and checking SwiftD \(r.version), then it restarts") { ProgressBar(value: f, color: .accentColor).frame(width: 120) }
        }
    }

    private var isUpdating: Bool { if case .installing = updater.state { return true } else { return false } }

    private func bar<Content: View>(_ text: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(text).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                content().fixedSize()
            }
            .padding(.horizontal, 18).padding(.vertical, 10)
            Divider()
        }
        .background(Color.accentColor.opacity(0.12))
    }

    // MARK: Link, folder and buttons

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("Link") {
                TextField("Link", text: $link, prompt: Text("https://drive.google.com/drive/folders/…"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(start)
                    .onChange(of: link) { _ in linkError = nil }
                PaddedButton("Paste") {
                    if let s = NSPasteboard.general.string(forType: .string) { link = s.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
                .fixedSize()
            }
            .disabled(engine.isRunning)
            if let e = linkError ?? engine.errorText {
                row("") { Text(e).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            }
            row("Save to") {
                Label(shortPath, systemImage: "folder").lineLimit(1).truncationMode(.head).help(destinationPath)
                Spacer(minLength: 8)
                PaddedButton("Choose folder", action: choose).disabled(engine.isRunning).fixedSize()
            }
            row("") { buttons.fixedSize() }.controlSize(.large).padding(.top, 4)
        }
    }

    private func row<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(label).foregroundStyle(.secondary).frame(width: 56, alignment: .leading)
            content()
        }
    }

    @ViewBuilder private var buttons: some View {
        switch engine.phase {
        case .idle, .stopped, .couldNotStart:
            PaddedButton("Start download", action: start).buttonStyle(.borderedProminent).disabled(isUpdating)
            if engine.phase != .idle, engine.savedCount > 0 { PaddedButton("Show in Finder", action: reveal) }
        case .running:
            if engine.isPaused {
                Button { engine.resume() } label: { Label("Resume", systemImage: "play.fill").padding(.horizontal, 6) }.buttonStyle(.borderedProminent)
            } else {
                Button { engine.pause() } label: { Label("Pause", systemImage: "pause.fill").padding(.horizontal, 6) }.disabled(engine.isStopping)
            }
            Button { engine.stop() } label: { Label(engine.isStopping ? "Stopping…" : "Stop", systemImage: "stop.fill").padding(.horizontal, 6) }
                .disabled(engine.isStopping)
        case .finished:
            if engine.retryableCount > 0 {
                PaddedButton("Retry \(engine.retryableCount) failed \(engine.retryableCount == 1 ? "file" : "files")") { follow = true; engine.retryFailed() }
                    .buttonStyle(.borderedProminent).disabled(isUpdating)
            }
            if engine.savedCount > 0 {
                if engine.retryableCount > 0 { PaddedButton("Show in Finder", action: reveal) }
                else { PaddedButton("Show in Finder", action: reveal).buttonStyle(.borderedProminent) }
            }
            PaddedButton("New download") { link = ""; engine.clear() }
        }
    }

    private var shortPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let inHome = destinationPath.hasPrefix(home + "/")
        let parts = (inHome ? String(destinationPath.dropFirst(home.count)) : destinationPath).split(separator: "/")
        return parts.isEmpty ? destinationPath : parts.joined(separator: " › ")
    }

    private func start() {
        guard !engine.isRunning, !isUpdating, engine.phase != .finished || !link.isEmpty else { return }
        do { _ = try parseLink(link) } catch {
            linkError = link.trimmingCharacters(in: .whitespaces).isEmpty ? "Paste a Google Drive link first." : error.localizedDescription
            return
        }
        linkError = nil
        follow = true
        engine.start(link: link, destination: destination)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.directoryURL = destination
        if panel.runModal() == .OK, let u = panel.url { destinationPath = u.path }
    }

    private func reveal() {
        NSWorkspace.shared.activateFileViewerSelecting([engine.resultURL ?? destination])
    }

    // MARK: Steps and overall progress

    private var stepRows: some View {
        VStack(spacing: 0) {
            ForEach(engine.steps.indices, id: \.self) { i in
                let step = engine.steps[i], paused = engine.isPaused && step.state == .active
                if i > 0 { Divider() }
                HStack(spacing: 10) {
                    stepIcon(step.state, paused: paused).frame(width: 18)
                    Text(step.title).fontWeight(step.state == .active ? .semibold : .regular)
                        .foregroundStyle(step.state == .notStarted ? .secondary : .primary)
                        .frame(width: 100, alignment: .leading)
                    Text(step.detail.isEmpty ? "Not started" : step.detail)
                        .foregroundStyle(.secondary).monospacedDigit().lineLimit(1).help(step.detail)
                    Spacer(minLength: 0)
                }
                .frame(height: 34)
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder private func stepIcon(_ s: StepState, paused: Bool) -> some View {
        switch s {
        case .notStarted: Image(systemName: "circle").foregroundStyle(.tertiary)
        case .active:
            if paused { Image(systemName: "pause.circle.fill").foregroundStyle(.orange) }
            else { Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.accentColor) }
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
        }
    }

    private var overall: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(engine.headline).fontWeight(.semibold)
                Spacer()
                if let f = engine.fraction { Text("\(Int((f * 100).rounded(.down)))%").foregroundStyle(.secondary) }
            }
            ProgressBar(value: engine.fraction ?? 0, color: barColor)
                .accessibilityLabel("Overall progress")
            Text(engine.subline).font(.callout).foregroundStyle(.secondary).lineLimit(2)
        }
        .monospacedDigit()
    }

    private var barColor: Color {
        if engine.isPaused || (engine.phase == .finished && !engine.failedIndices.isEmpty) { return .orange }
        return engine.phase == .finished ? .green : .accentColor
    }

    // MARK: Files

    private var fileHeader: some View {
        HStack {
            Text(engine.items.isEmpty ? "Files" : engine.items.count == 1 ? "1 file" : "All \(engine.items.count) files").fontWeight(.semibold)
            Spacer()
            if engine.current != nil, !follow {
                Button(engine.phase == .finished ? "Go to failed file" : "Go to current file") { follow = true }.controlSize(.small)
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 36)
    }

    @ViewBuilder private var fileList: some View {
        if engine.items.isEmpty {
            Text(engine.isRunning ? "Reading the folder list…" : "Files appear here once the link is checked")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let digits = CGFloat(max(2, String(engine.items.count).count))
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(engine.items.enumerated()), id: \.element.id) { i, item in
                            FileRow(number: i + 1, numberWidth: digits * 9, item: item, isCurrent: engine.isActive(i),
                                    retry: engine.canRetryNow(item) && !isUpdating ? { engine.retry(item.id) } : nil)
                        }
                    }
                }
                .onChange(of: engine.current) { _ in reveal(proxy) }
                .onChange(of: follow) { _ in reveal(proxy) }
                // Scrolling by hand stops the list from jumping back to the current file.
                .onReceive(NotificationCenter.default.publisher(for: NSScrollView.willStartLiveScrollNotification)) { _ in
                    if engine.current != nil { follow = false }
                }
            }
        }
    }

    private func reveal(_ proxy: ScrollViewProxy) {
        guard follow, let c = engine.current, engine.items.indices.contains(c) else { return }
        proxy.scrollTo(engine.items[c].id, anchor: .center)
    }
}

struct PaddedButton: View {
    var title: String
    var action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View { Button(action: action) { Text(title).padding(.horizontal, 6) } }
}

struct ProgressBar: View {
    var value: Double
    var color: Color

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                Capsule().fill(color).frame(width: value <= 0 ? 0 : max(6, g.size.width * min(1, value)))
            }
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityValue("\(Int(value * 100)) percent")
    }
}

struct FileRow: View {
    var number: Int
    var numberWidth: CGFloat
    var item: FileItem
    var isCurrent: Bool
    var retry: (() -> Void)?

    private var percent: Double {
        guard let s = item.size, s > 0 else { return 0 }
        return Double(item.received) / Double(s)
    }

    var body: some View {
        HStack(spacing: 10) {
            Text("\(number)").foregroundStyle(.secondary).frame(width: numberWidth, alignment: .trailing)
            Image(systemName: look.icon).foregroundStyle(look.color).frame(width: 18)
            Text((item.path + [item.name]).joined(separator: " › ")).lineLimit(1).truncationMode(.middle)
                .help((item.path + [item.name]).joined(separator: " › "))
            Spacer(minLength: 8)
            Text(item.size.map(formatBytes) ?? (item.status == .exported ? formatBytes(item.received) : "")).foregroundStyle(.secondary)
            Group {
                if item.status == .downloading, item.size != nil { ProgressBar(value: percent, color: .accentColor) }
                else { Text(look.text).foregroundStyle(look.color).lineLimit(1).help(look.text) }
            }
            .frame(width: item.status.isFailed ? 230 : 130, alignment: .leading)
            if item.status.isFailed {
                Group {
                    if let retry = retry { Button(action: retry) { Text("Retry").padding(.horizontal, 6) }.accessibilityLabel("Retry \(item.name)") }
                }
                .frame(width: 70, alignment: .trailing)
            }
        }
        .monospacedDigit()
        .padding(.horizontal, 18)
        .frame(height: 38)
        .background(isCurrent ? Color.primary.opacity(0.07) : .clear)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
    }

    private var look: (icon: String, text: String, color: Color) {
        switch item.status {
        case .waiting: return ("clock", "Waiting", .secondary)
        case .willRetry(let n): return ("arrow.clockwise", "Will retry, \(n) of \(Engine.mostRetries)", .orange)
        case .onHold: return ("pause.fill", item.size == nil ? "On hold" : "On hold at \(Int(percent * 100))%", .orange)
        case .notDownloaded: return ("minus", "Not downloaded", .secondary)
        case .downloading: return ("arrow.down", "Downloading", .accentColor)
        case .paused: return ("pause.fill", item.size == nil ? "Paused" : "Paused at \(Int(percent * 100))%", .orange)
        case .downloaded: return ("checkmark", "Downloaded", .secondary)
        case .checking: return ("arrow.triangle.2.circlepath", "Checking", .accentColor)
        case .verified: return ("checkmark.circle.fill", "Size matches", .green)
        case .exported: return ("checkmark.circle.fill", "Exported", .green)
        case .failed(let why): return ("exclamationmark.circle.fill", why, .red)
        }
    }
}
