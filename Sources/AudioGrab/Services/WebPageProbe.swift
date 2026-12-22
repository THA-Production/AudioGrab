import AppKit
import WebKit

/// Loads a page in a private, logged-out web view and waits for it to show something.
///
/// Used for pages whose content only appears after their own scripts run, which yt-dlp can't do
/// (Instagram and TikTok "sound" pages). The web view keeps no cookies or history (a non-persistent
/// data store) and never signs in: it sees what any visitor sees.
@MainActor
final class WebPageProbe: NSObject {
    /// Runs `script` in the page every half second until it returns a string, or `timeout` passes.
    /// The script should return null until the page is ready.
    static func run(_ page: URL, script: String, timeout: TimeInterval) async -> String? {
        await WebPageProbe().wait(for: page, script: script, timeout: timeout)
    }

    private let webView: WKWebView
    private var window: NSWindow?

    private override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.applicationNameForUserAgent = "Version/17.0 Safari/605.1.15"
        configuration.mediaTypesRequiringUserActionForPlayback = .all // never start playing
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 700), configuration: configuration)
        super.init()
    }

    private func wait(for page: URL, script: String, timeout: TimeInterval) async -> String? {
        // Hosted in an invisible window so the page renders (and counts as visible) like in a tab.
        let host = NSWindow(contentRect: webView.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        host.contentView = webView
        host.alphaValue = 0
        host.ignoresMouseEvents = true
        host.isReleasedWhenClosed = false
        host.orderBack(nil)
        window = host
        defer { teardown() }

        webView.load(URLRequest(url: page))
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if let result = try? await webView.evaluateJavaScript(script) as? String, !result.isEmpty {
                return result
            }
        }
        return nil
    }

    private func teardown() {
        webView.stopLoading()
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
    }
}
