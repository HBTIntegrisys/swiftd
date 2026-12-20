import SwiftUI

/// The sign-in as the window sees it.
@MainActor
final class Account: ObservableObject {
    enum State: Equatable { case noClient, signedOut, signingIn, signedIn(String), expired, failed(String) }

    @Published private(set) var state: State
    let auth: GoogleAuth
    private let log: AppLog
    private var job: Task<Void, Never>?

    init(auth: GoogleAuth, log: AppLog? = nil) {
        self.auth = auth
        self.log = log ?? .shared
        state = .signedOut
        refresh()
        auth.onChange = { [weak self] in Task { @MainActor in self?.refresh() } }
    }

    var email: String? { if case .signedIn(let e) = state { return e } else { return nil } }
    var isSignedIn: Bool { email != nil }

    private func refresh() {
        if state == .signingIn { return }
        if auth.client == nil { state = .noClient }
        else if auth.isSignedIn { state = .signedIn(auth.email ?? "your Google account") }
        else if auth.expired { state = .expired }
        else if case .failed = state {} else { state = .signedOut }
    }

    /// Runs `then` once signed in, such as trying a download again.
    func signIn(then: (() -> Void)? = nil) {
        guard state != .signingIn, auth.client != nil else { return }
        state = .signingIn
        log.info("Signing in with Google")
        job = Task {
            do {
                try await auth.signIn()
                state = .signedOut
                refresh()
                log.info("Signed in with Google")
                then?()
            } catch {
                let e = error as? SignInError
                state = e == .cancelled ? .signedOut : .failed(error.localizedDescription)
                if e != .cancelled { log.warning("Sign-in didn't finish. \(error.localizedDescription)") }
                refresh()
            }
        }
    }

    var client: GoogleClient? { auth.client }

    /// Returns why the client can't be used, or nil once it's saved.
    func saveClient(id: String, secret: String) -> String? {
        if let p = GoogleClient.problem(id: id, secret: secret) { return p }
        state = .signedOut
        Task {
            await auth.setClient(GoogleClient(id: id, secret: secret))
            log.info("Google client set up (\(auth.client?.shortID ?? ""))")
            refresh()
        }
        return nil
    }

    func removeClient() {
        Task {
            await auth.removeClient()
            state = .noClient
            log.info("Google client removed")
        }
    }

    func cancel() { job?.cancel() }

    func openPageAgain() { if let u = auth.lastSignInPage { NSWorkspace.shared.open(u) } }

    func signOut() {
        Task {
            await auth.signOut()
            state = .signedOut
            log.info("Signed out of Google")
        }
    }
}

enum SettingsSection: String, Identifiable { case account, general; var id: String { rawValue } }

/// The strip at the top of the window that the gear menu opens.
struct SettingsStrip: View {
    var section: SettingsSection
    @ObservedObject var account: Account
    var close: () -> Void
    @AppStorage("checkUpdatesDaily") private var checkUpdates = true
    @AppStorage("keepAwake") private var keepAwake = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(section == .account ? "Account" : "General", systemImage: section == .account ? "person.crop.circle" : "slider.horizontal.3")
                    .fontWeight(.semibold)
                Spacer()
                Button(action: close) { Image(systemName: "xmark").frame(width: 22, height: 22).contentShape(Rectangle()) }
                    .buttonStyle(.borderless).help("Close").accessibilityLabel("Close \(section == .account ? "Account" : "General")")
            }
            if section == .account { accountBody } else { generalBody }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .background(Color.primary.opacity(0.05))
        .overlay(alignment: .bottom) { Divider() }
    }

    @State private var editing = false
    @State private var clientID = ""
    @State private var secret = ""
    @State private var problem: String?
    static let guide = URL(string: "https://developers.google.com/workspace/guides/create-credentials#desktop-app")!

    @ViewBuilder private var accountBody: some View {
        if account.state == .noClient || editing { clientForm } else { signInBody }
    }

    /// The person's own Google client: where sign-in starts.
    @ViewBuilder private var clientForm: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(editing ? "Change your Google client" : "Set up Google sign-in").fontWeight(.medium)
            Text("Signing in is optional. It lets SwiftD download private files and subfolders your account can open, using your own Google Cloud client.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: 4) {
            Text("Don't have a client ID and secret?").foregroundStyle(.secondary)
            Link("Click here for Google's guide.", destination: SettingsStrip.guide)
        }
        .font(.callout)
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            GridRow {
                Text("Client ID").font(.callout)
                TextField("Client ID", text: $clientID, prompt: Text("1234…apps.googleusercontent.com")).labelsHidden().textFieldStyle(.roundedBorder)
            }
            GridRow {
                Text("Client secret").font(.callout)
                SecureField("Client secret", text: $secret, prompt: Text("GOCSPX-…")).labelsHidden().textFieldStyle(.roundedBorder)
            }
            if let p = problem {
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    Text(p).font(.callout).foregroundStyle(.red)
                }
            }
            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                HStack(spacing: 8) {
                    PaddedButton("Save", action: save).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    if editing { PaddedButton("Cancel") { editing = false; problem = nil } }
                }
                .controlSize(.small)
            }
        }
        .padding(.top, 4)
        .onChange(of: clientID) { _ in problem = nil }
        .onChange(of: secret) { _ in problem = nil }
    }

    private func save() {
        problem = account.saveClient(id: clientID, secret: secret)
        if problem == nil { editing = false; secret = "" }
    }

    @ViewBuilder private var signInBody: some View {
        let tail = account.client?.shortID ?? ""
        let (title, text): (String, String) = {
            switch account.state {
            case .noClient: return ("", "")
            case .signedOut: return ("Not signed in", "Your Google client is ready (\(tail)). Sign in to download files your account can open. SwiftD asks only to view and download, never to change anything.")
            case .signingIn: return ("Finish signing in in your browser", "Choose your account on Google's page and allow SwiftD to view your Drive files. You'll come back here afterwards.")
            case .signedIn(let e): return (e, "Signed in through your own Google client (\(tail)). Kept in your Mac's Keychain; after an update, macOS may ask once to let SwiftD use it.")
            case .expired: return ("Sign in again", "Google ended SwiftD's access, for example after a password change, or after 7 days if your Google app is still in testing.")
            case .failed(let why): return ("Sign-in didn't finish", why)
            }
        }()
        VStack(alignment: .leading, spacing: 2) {
            Text(title).fontWeight(.medium)
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: 8) {
            switch account.state {
            case .noClient: EmptyView()
            case .signedOut, .failed:
                PaddedButton(account.state == .signedOut ? "Sign in with Google" : "Try again") { account.signIn() }.buttonStyle(.borderedProminent)
                PaddedButton("Change client") { clientID = account.client?.id ?? ""; secret = ""; editing = true }
            case .signingIn:
                PaddedButton("Open the page again") { account.openPageAgain() }
                PaddedButton("Cancel") { account.cancel() }
            case .signedIn:
                PaddedButton("Sign out") { account.signOut() }
                PaddedButton("Remove client") { account.removeClient() }
            case .expired:
                PaddedButton("Sign in again") { account.signIn() }.buttonStyle(.borderedProminent)
                PaddedButton("Remove client") { account.removeClient() }
            }
        }
        .controlSize(.small).padding(.top, 2)
    }

    @ViewBuilder private var generalBody: some View {
        Toggle("Check for updates every day", isOn: $checkUpdates)
        Toggle("Keep the Mac awake while downloading", isOn: $keepAwake)
    }
}
