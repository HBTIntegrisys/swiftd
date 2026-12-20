import SwiftUI

struct ContentView: View {
    @ObservedObject var engine: Engine
    @ObservedObject var updater: Updater
    @ObservedObject var recents: Recents
    @ObservedObject var account: Account
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL
    @AppStorage("destination") private var destinationPath = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].path
    @State var link = ""
    @State private var linkError: String?
    @State private var follow = true
    @State private var showsRecent = false
    @State var section: SettingsSection?
    @State private var showsNoAccess = false
    /// The link to try again once signed in.
    @State private var afterSignIn: String?
    @State var offer: RecentDownload?
    /// What to go back to on "Not now".
    @State private var earlierDestination: String?

    private var destination: URL { URL(fileURLWithPath: destinationPath) }

    var body: some View {
        VStack(spacing: 0) {
            if let s = section { SettingsStrip(section: s, account: account) { section = nil } }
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
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { section = .account } label: { Label("Account: " + accountLine, systemImage: "person.crop.circle") }
                    Button { section = .general } label: { Label("General", systemImage: "slider.horizontal.3") }
                } label: { Image(systemName: "gearshape") }
                    .help("Settings")
                    .accessibilityLabel("Settings")
            }
        }
        .task { await updater.checkDaily() }
        .onChange(of: engine.phase) { phase in
            if phase == .stopped || phase == .couldNotStart { offer = recents.match(link) }
            if phase == .couldNotStart, engine.linkNeedsAccess { showsNoAccess = true }
        }
        .alert("This link can't be opened", isPresented: $showsNoAccess) {
            if account.isSignedIn {
                Button("OK", role: .cancel) {}
            } else if account.state == .noClient {
                Button("Set up sign-in") { section = .account; afterSignIn = link }
                Button("OK", role: .cancel) {}
            } else {
                Button("Sign in with Google") { signInThenRetry(link) }
                Button("OK", role: .cancel) {}
            }
        } message: {
            if let e = account.email { Text("Your account (\(e)) can't open it. Ask the owner to share it with you.") }
            else if account.state == .noClient { Text("It may be private, or shared only with certain people. If your Google account has access, set up sign-in and try again.") }
            else { Text("It may be private, or shared only with certain people. If your Google account has access, sign in and try again.") }
        }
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
                HStack(spacing: 4) {
                    TextField("Link", text: $link, prompt: Text("https://drive.google.com/drive/folders/…"))
                        .labelsHidden()
                        .textFieldStyle(.plain)
                        .onSubmit { if let o = offer, o.state != .missing { proceed(o) } else { start() } }
                        .onChange(of: link) { _ in linkChanged() }
                    Button { showsRecent.toggle() } label: {
                        Image(systemName: "chevron.down").fontWeight(.semibold).frame(width: 26, height: 20).contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help("Recent downloads")
                    .accessibilityLabel("Recent downloads")
                    .popover(isPresented: $showsRecent, arrowEdge: .bottom) {
                        RecentMenu(recents: recents) { showsRecent = false; select($0) }
                    }
                }
                .padding(.leading, 8).padding(.trailing, 3).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.18)))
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
                Label(folderTrail(destinationPath), systemImage: "folder").lineLimit(1).truncationMode(.head).help(destinationPath)
                Spacer(minLength: 8)
                PaddedButton("Choose folder", action: choose).disabled(engine.isRunning).fixedSize()
            }
            if let o = offer, !engine.isRunning {
                row("") {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(o.question.title).fontWeight(.semibold)
                        Text(o.question.text).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.12)))
                }
            }
            row("") {
                HStack(spacing: 8) {
                    if let o = offer, !engine.isRunning { offerButtons(o) } else { buttons }
                    if let e = account.email {
                        Label("Using \(e)", systemImage: "person.crop.circle.badge.checkmark").font(.callout).foregroundStyle(.secondary).lineLimit(1).padding(.leading, 6)
                    }
                }
                .fixedSize()
            }
            .controlSize(.large).padding(.top, 4)
        }
    }

    private func row<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(label).foregroundStyle(.secondary).frame(width: 56, alignment: .leading)
            content()
        }
    }

    private var accountLine: String {
        switch account.state {
        case .signedIn(let e): return e
        case .signingIn: return "signing in…"
        case .expired: return "sign in again"
        case .noClient: return "not set up"
        default: return "not signed in"
        }
    }

    /// Signs in, then picks up where things stopped: the whole link, or the files that needed access.
    private func signInThenRetry(_ again: String?) {
        section = .account
        account.signIn {
            section = nil
            guard !engine.isRunning else { return }
            if let l = again, l == link, engine.phase == .couldNotStart || engine.phase == .idle { start() }
            else if engine.needsSignInCount > 0 { follow = true; engine.retryNeedingSignIn() }
        }
    }

    // MARK: Recent downloads

    @ViewBuilder private func offerButtons(_ o: RecentDownload) -> some View {
        switch o.state {
        case .unfinished:
            PaddedButton("Continue") { proceed(o) }.buttonStyle(.borderedProminent).disabled(isUpdating)
            PaddedButton("Start over", action: start).disabled(isUpdating)
        case .finished:
            PaddedButton(o.isFolder ? "Check for new files" : "Check for changes") { proceed(o) }.buttonStyle(.borderedProminent).disabled(isUpdating)
            PaddedButton("Download again", action: start).disabled(isUpdating)
        case .missing:
            PaddedButton("Download again", action: start).buttonStyle(.borderedProminent).disabled(isUpdating)
        }
        PaddedButton("Not now") {
            if let d = earlierDestination { destinationPath = d }
            earlierDestination = nil
            offer = nil
            link = ""
            engine.clear()
        }
    }

    private func select(_ r: RecentDownload) {
        guard !engine.isRunning else { return }
        if earlierDestination == nil { earlierDestination = destinationPath }
        destinationPath = r.destination
        engine.setLimit(r.limit)
        engine.show(r)
        linkError = nil
        offer = r
        if link != r.link { link = r.link }
    }

    /// Pasting a link that was used before brings up the same question as choosing it from the list.
    private func linkChanged() {
        linkError = nil
        guard !engine.isRunning, offer?.link != link else { return }
        if let r = recents.match(link) { select(r) } else if offer != nil {
            offer = nil
            if let d = earlierDestination { destinationPath = d }
            earlierDestination = nil
            engine.clear()
        }
    }

    private func proceed(_ r: RecentDownload) {
        guard !engine.isRunning, !isUpdating else { return }
        offer = nil
        earlierDestination = nil
        follow = true
        engine.start(link: link, destination: URL(fileURLWithPath: r.destination), continuing: r)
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
            if engine.needsSignInCount > 0, !account.isSignedIn {
                let n = engine.needsSignInCount, files = n == 1 ? "file" : "files"
                if account.state == .noClient {
                    PaddedButton("Set up sign-in for \(n) \(files)") { section = .account }.buttonStyle(.borderedProminent)
                } else {
                    PaddedButton("Sign in and retry \(n) \(files)") { signInThenRetry(nil) }.buttonStyle(.borderedProminent)
                }
            }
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

    private func start() {
        guard !engine.isRunning, !isUpdating, engine.phase != .finished || !link.isEmpty else { return }
        do { _ = try parseLink(link) } catch {
            linkError = link.trimmingCharacters(in: .whitespaces).isEmpty ? "Paste a Google Drive link first." : error.localizedDescription
            return
        }
        linkError = nil
        offer = nil
        earlierDestination = nil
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
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                Text(engine.subline).lineLimit(2)
                if engine.elapsed >= 1 {
                    Label((engine.isRunning ? "Elapsed " : engine.phase == .finished ? "Took " : "So far ") + formatTime(engine.elapsed), systemImage: "clock")
                        .labelStyle(TightLabel()).fixedSize()
                }
                if let left = engine.remaining { Text(left).fixedSize() }
                Spacer(minLength: 0)
            }
            .font(.callout).foregroundStyle(.secondary)
        }
        .monospacedDigit()
    }

    private var barColor: Color {
        if engine.isPaused || (engine.phase == .finished && !engine.failedIndices.isEmpty) { return .orange }
        if let o = offer, !engine.isRunning { return o.state == .finished ? .green : .orange }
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
            Text(engine.isRunning ? "Scanning the folder…" : "Files appear here once the link is checked")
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

private struct TightLabel: LabelStyle {
    func makeBody(configuration c: Configuration) -> some View { HStack(spacing: 4) { c.icon; c.title } }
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
