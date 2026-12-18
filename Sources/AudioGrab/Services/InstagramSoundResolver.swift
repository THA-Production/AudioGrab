import AppKit
import WebKit

/// Reads an Instagram "sound" page the way any visitor's browser does.
///
/// Instagram's own player on `instagram.com/reels/audio/<id>/` loads the sound as a plain audio
/// file, even for visitors who aren't logged in. yt-dlp can't run the page's scripts, so it has no
/// support for these pages; here a real browser engine (WebKit) loads the page and we read the
/// audio file address the player ends up with. Nothing is logged in, no cookies are kept, and
/// only what Instagram shows to everyone is read.
///
/// Not every sound is shown to logged-out visitors, and what is shown is the sound's stored clip
/// (often 10–100 seconds), not necessarily a full song.
@MainActor
final class InstagramSoundResolver: NSObject {
    struct Sound: Sendable {
        var mediaURL: URL
        var duration: Double?
        /// The account behind an "Original audio" sound, when the page names one.
        var account: String?
    }

    static func resolve(_ page: URL, timeout: TimeInterval = 20) async -> Sound? {
        await InstagramSoundResolver().run(page, timeout: timeout)
    }

    private let webView: WKWebView
    private var window: NSWindow?

    private override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()       // logged out, nothing stored
        configuration.applicationNameForUserAgent = "Version/17.0 Safari/605.1.15"
        configuration.mediaTypesRequiringUserActionForPlayback = .all // never start playing
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 700), configuration: configuration)
        super.init()
    }

    private func run(_ page: URL, timeout: TimeInterval) async -> Sound? {
        // Hosted in an invisible window so the page renders like it would in a tab.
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
            if let sound = await probe() { return sound }
        }
        return nil
    }

    private func teardown() {
        webView.stopLoading()
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
    }

    /// Asks the page whether its audio player has a file yet.
    private func probe() async -> Sound? {
        let script = """
        (function () {
          var a = document.querySelector('audio');
          var src = a ? (a.currentSrc || a.src) : null;
          return JSON.stringify({ src: src || null, dur: a && isFinite(a.duration) ? a.duration : null, title: document.title });
        })()
        """
        guard let json = try? await webView.evaluateJavaScript(script) as? String,
              let data = json.data(using: .utf8),
              let info = try? JSONDecoder().decode(Probe.self, from: data),
              let source = info.src, let url = URL(string: source),
              let host = url.host?.lowercased(),
              url.scheme == "https",
              // Only Instagram's own media servers.
              host.hasSuffix("fbcdn.net") || host.hasSuffix("cdninstagram.com") else { return nil }
        return Sound(mediaURL: url, duration: info.dur, account: Self.account(fromTitle: info.title))
    }

    private struct Probe: Decodable {
        var src: String?
        var dur: Double?
        var title: String?
    }

    /// "someone | Original audio on Instagram" -> "someone". A generic title gives nothing.
    static func account(fromTitle title: String?) -> String? {
        guard let title, let bar = title.range(of: " | ") else { return nil }
        let name = String(title[..<bar.lowerBound]).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
}
