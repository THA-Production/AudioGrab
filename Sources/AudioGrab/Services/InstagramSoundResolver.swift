import Foundation

/// Reads an Instagram "sound" page the way any visitor's browser does.
///
/// Instagram's own player on `instagram.com/reels/audio/<id>/` loads the sound as a plain audio
/// file, even for visitors who aren't logged in. yt-dlp can't run the page's scripts, so it has no
/// support for these pages; here a real browser engine loads the page (see `WebPageProbe`) and we
/// read the audio file address the player ends up with.
///
/// Not every sound is shown to logged-out visitors, and what is shown is the sound's stored clip
/// (often 10–100 seconds), not necessarily a full song.
@MainActor
enum InstagramSoundResolver {
    struct Sound: Sendable {
        var mediaURL: URL
        var duration: Double?
        /// The account behind an "Original audio" sound, when the page names one.
        var account: String?
    }

    static func resolve(_ page: URL, timeout: TimeInterval = 20) async -> Sound? {
        // Ready once the player has an audio file hosted on Instagram's own media servers.
        let script = """
        (function () {
          var a = document.querySelector('audio');
          var src = a ? (a.currentSrc || a.src) : null;
          if (!src || !/^https:\\/\\/[^\\/]*(fbcdn\\.net|cdninstagram\\.com)\\//i.test(src)) return null;
          return JSON.stringify({ src: src, dur: isFinite(a.duration) ? a.duration : null, title: document.title });
        })()
        """
        guard let json = await WebPageProbe.run(page, script: script, timeout: timeout),
              let info = try? JSONDecoder().decode(Probe.self, from: Data(json.utf8)),
              let url = URL(string: info.src) else { return nil }
        return Sound(mediaURL: url, duration: info.dur, account: account(fromTitle: info.title))
    }

    private struct Probe: Decodable {
        var src: String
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
