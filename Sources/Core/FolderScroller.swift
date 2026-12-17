import AppKit
import WebKit

/// Opens the folder's own page out of sight and scrolls until nothing more loads, to prove the list is complete.
/// It only scrolls and reads. It is signed out, keeps nothing afterwards, and may only visit Google pages.
@MainActor
final class FolderScroller: NSObject, WKNavigationDelegate {
    struct Found { var id: String; var name: String }
    enum Outcome { case reachedEnd([Found]); case incomplete }

    private var web: WKWebView?
    private var window: NSWindow?
    private var loadFailed = false

    private static let step = """
    (() => {
      const items = [];
      for (const el of document.querySelectorAll('[role=main] [data-id]')) {
        if (!/^[\\w-]{10,}$/.test(el.dataset.id)) continue;
        const title = el.querySelector('strong, [data-column-field="6"] strong');
        items.push([el.dataset.id, (title || el).innerText.split('\\n')[0].trim()]);
      }
      const box = [...document.querySelectorAll('[role=main], [role=main] *')]
        .filter(e => e.scrollHeight > e.clientHeight + 1 && /auto|scroll/.test(getComputedStyle(e).overflowY))
        .sort((a, b) => b.scrollHeight - a.scrollHeight)[0];
      if (box) box.scrollTop += box.clientHeight * 0.8;
      return {ready: !!document.querySelector('[role=main]'), items,
              height: box ? box.scrollHeight : 0,
              atEnd: !box || box.scrollTop + box.clientHeight >= box.scrollHeight - 2};
    })()
    """

    /// `checkpoint` waits while the app is paused and throws once it is stopped.
    func scroll(_ ref: DriveRef, expected: Int?, checkpoint: () async throws -> Void,
                progress: (Int) -> Void) async throws -> Outcome {
        defer { close() }
        open(ref)
        var found: [String: String] = [:], order: [String] = []
        var quiet = 0, height = -1.0, sinceGrowth = 0, started = false
        while true {
            try await checkpoint()
            try await Task.sleep(nanoseconds: 500_000_000)
            sinceGrowth += 1
            if loadFailed || sinceGrowth > 60 { return .incomplete }
            guard let r = try? await web?.evaluateJavaScript(FolderScroller.step) as? [String: Any],
                  r["ready"] as? Bool == true, let items = r["items"] as? [[String]] else { continue }
            let before = order.count
            for i in items where found[i[0]] == nil { found[i[0]] = i[1]; order.append(i[0]) }
            let h = (r["height"] as? NSNumber)?.doubleValue ?? 0
            if order.count > before { sinceGrowth = 0; progress(order.count) }
            // An empty page may simply not have drawn yet, so give it longer unless the folder is known to be empty.
            if !started && order.isEmpty && expected != 0 && sinceGrowth < 30 { continue }
            started = true
            quiet = r["atEnd"] as? Bool == true && order.count == before && h == height ? quiet + 1 : 0
            height = h
            if quiet >= 5 {
                // Stopping short of the list means Drive stopped feeding the page, not that the end was reached.
                if let e = expected, order.count < e, sinceGrowth < 24 { continue }
                return .reachedEnd(order.map { Found(id: $0, name: found[$0]!) })
            }
        }
    }

    private func open(_ ref: DriveRef) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let frame = NSRect(x: 0, y: 0, width: 1100, height: 900)
        let web = WKWebView(frame: frame, configuration: config)
        web.navigationDelegate = self
        // Drive loads more items only while the page counts as visible. Switching off WebKit's check for covered
        // windows lets it work off screen; without that switch, a barely visible window at the screen edge does the same.
        let hidden = FolderScroller.ignoreOcclusion(web)
        let screen = NSScreen.main?.frame ?? .zero
        let origin = hidden ? NSPoint(x: -20000, y: -20000) : NSPoint(x: screen.maxX - 1, y: screen.minY)
        let window = NSWindow(contentRect: NSRect(origin: origin, size: frame.size), styleMask: .borderless, backing: .buffered, defer: false)
        if !hidden { window.alphaValue = 0.01 }
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.transient, .ignoresCycle]
        window.contentView = web
        window.orderFrontRegardless()
        self.web = web
        self.window = window
        loadFailed = false
        var c = URLComponents(string: "https://drive.google.com/drive/folders/\(ref.id)")!
        c.queryItems = [.init(name: "hl", value: "en")] + (ref.key.map { [.init(name: "resourcekey", value: $0)] } ?? [])
        web.load(URLRequest(url: c.url!))
    }

    private static func ignoreOcclusion(_ web: WKWebView) -> Bool {
        let name = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        guard web.responds(to: name) else { return false }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(web.method(for: name), to: Setter.self)(web, name, false)
        return true
    }

    private func close() {
        web?.stopLoading()
        web?.navigationDelegate = nil
        window?.contentView = nil
        window?.close()
        web = nil
        window = nil
    }

    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let u = a.request.url, a.targetFrame != nil else { return .cancel }
        if u.scheme == "about" || u.scheme == "blob" { return .allow }
        let h = u.host ?? ""
        let ok = u.scheme == "https" && (h.hasSuffix(".google.com") || h.hasSuffix(".googleusercontent.com") || h.hasSuffix(".gstatic.com"))
        if a.targetFrame?.isMainFrame == true && (!ok || h == "accounts.google.com") { loadFailed = true; return .cancel }
        return ok ? .allow : .cancel
    }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { loadFailed = true }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { loadFailed = true }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { loadFailed = true }
}
