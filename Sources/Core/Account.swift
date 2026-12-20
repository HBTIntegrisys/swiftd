import SwiftUI

/// The sign-in as the window sees it.
@MainActor
final class Account: ObservableObject {
    enum State: Equatable { case unavailable, signedOut, signingIn, signedIn(String), expired, failed(String) }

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
        if auth.client == nil { state = .unavailable }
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

    @ViewBuilder private var accountBody: some View {
        let (title, text): (String, String) = {
            switch account.state {
            case .unavailable: return ("Sign-in isn't available", "This copy of SwiftD was built without Google sign-in. Public links work as usual.")
            case .signedOut: return ("Not signed in", "Sign in to also download files and subfolders that your Google account can open. SwiftD asks only to view and download, never to change anything.")
            case .signingIn: return ("Finish signing in in your browser", "Choose your account on Google's page and allow SwiftD to view your Drive files. You'll come back here afterwards.")
            case .signedIn(let e): return (e, "Signed in. SwiftD uses this account for files and subfolders it can open. Kept in your Mac's Keychain; after an update, macOS may ask once to let SwiftD use it.")
            case .expired: return ("Sign in again", "Google ended SwiftD's access, for example after a password change. Public links still work.")
            case .failed(let why): return ("Sign-in didn't finish", why)
            }
        }()
        VStack(alignment: .leading, spacing: 2) {
            Text(title).fontWeight(.medium)
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: 8) {
            switch account.state {
            case .unavailable: EmptyView()
            case .signedOut: PaddedButton("Sign in with Google") { account.signIn() }.buttonStyle(.borderedProminent)
            case .signingIn:
                PaddedButton("Open the page again") { account.openPageAgain() }
                PaddedButton("Cancel") { account.cancel() }
            case .signedIn: PaddedButton("Sign out") { account.signOut() }
            case .expired:
                PaddedButton("Sign in again") { account.signIn() }.buttonStyle(.borderedProminent)
                PaddedButton("Sign out") { account.signOut() }
            case .failed: PaddedButton("Try again") { account.signIn() }.buttonStyle(.borderedProminent)
            }
        }
        .controlSize(.small).padding(.top, 2)
    }

    @ViewBuilder private var generalBody: some View {
        Toggle("Check for updates every day", isOn: $checkUpdates)
        Toggle("Keep the Mac awake while downloading", isOn: $keepAwake)
    }
}
