import SwiftUI

@main
struct SwiftDApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("SwiftD", id: "main") {
            ContentView(engine: delegate.engine, updater: delegate.updater, recents: .shared, account: delegate.account)
        }
        .defaultSize(width: 660, height: 900)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                Button("Check for Updates") { Task { await delegate.updater.check() } }
            }
        }
        Window("SwiftD logs", id: "logs") { LogView(log: .shared) }
            .defaultSize(width: 720, height: 480)
            .keyboardShortcut("l")
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let account = Account(auth: GoogleAuth())
    lazy var engine = Engine(client: DriveClient(auth: account.auth), recents: .shared)
    let updater = Updater()

    func applicationDidFinishLaunching(_ n: Notification) {
        #if arch(arm64)
        let chip = "Apple chip"
        #else
        let chip = "Intel"
        #endif
        let v = ProcessInfo.processInfo.operatingSystemVersion
        AppLog.shared.info("SwiftD \(updater.current) started, macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion), \(chip)")
    }

    func applicationWillTerminate(_ n: Notification) { AppLog.shared.info("SwiftD closed") }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard engine.isRunning else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Stop the download and quit?"
        alert.informativeText = "Finished files stay in your folder. You can continue later from the arrow in the link field."
        alert.addButton(withTitle: "Stop and quit")
        alert.addButton(withTitle: "Keep downloading")
        guard alert.runModal() == .alertFirstButtonReturn else {
            // The window may already be closed, so bring it back.
            app.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
            return .terminateCancel
        }
        Task {
            await engine.stopAndWait()
            app.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
