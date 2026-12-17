import SwiftUI

@main
struct DriveDownloaderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Drive Downloader", id: "main") {
            ContentView(engine: delegate.engine)
        }
        .defaultSize(width: 640, height: 780)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let engine = Engine()

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard engine.isRunning else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Stop the download and quit?"
        alert.informativeText = "Finished files stay in your folder. The unfinished one is removed."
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
