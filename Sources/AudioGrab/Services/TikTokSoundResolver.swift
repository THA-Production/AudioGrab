import Foundation

/// TikTok "sound" pages (`tiktok.com/music/<name>-<id>`).
///
/// yt-dlp's own extractor for these pages is marked broken, but ordinary TikTok video links work
/// fine. The sound page lists the videos that use the sound, so we open it like a visitor would,
/// take the first video (for an "original sound" that is the video it came from) and let yt-dlp
/// save that video's audio.
@MainActor
enum TikTokSoundResolver {
    struct Sound: Sendable {
        /// A normal TikTok video link that uses this sound.
        var videoURL: URL
        /// "PlaqueBoyMax - original sound"
        var name: String
    }

    static func resolve(_ page: URL, timeout: TimeInterval = 25) async -> Sound? {
        // Ready once the page shows the sound's own title and creator (the document title is still a
        // generic one at first) and at least one video that uses it.
        let script = """
        (function () {
          var a = document.querySelector('a[href*="/video/"]');
          var t = document.querySelector('[data-e2e="music-title"]') || document.querySelector('h1');
          if (!a || !t || !t.innerText.trim()) return null;
          var href = a.href.split('?')[0];
          if (!/^https:\\/\\/www\\.tiktok\\.com\\/@[^\\/]+\\/video\\/\\d+/.test(href)) return null;
          var c = document.querySelector('[data-e2e="music-creator"]');
          return JSON.stringify({ video: href, title: t.innerText.trim(), creator: c ? c.innerText.trim() : '' });
        })()
        """
        guard let json = await WebPageProbe.run(page, script: script, timeout: timeout),
              let info = try? JSONDecoder().decode(Probe.self, from: Data(json.utf8)),
              let url = URL(string: info.video) else { return nil }
        let title = info.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let creator = (info.creator ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = creator.isEmpty ? title : "\(creator) - \(title)"
        return Sound(videoURL: url, name: name)
    }

    private struct Probe: Decodable {
        var video: String
        var title: String
        var creator: String?
    }
}

enum TikTokLinks {
    /// Short share links (vm.tiktok.com/…, vt.tiktok.com/…, tiktok.com/t/…) hide what they point to:
    /// follow the redirect to find out whether it is a video or a sound.
    static func expand(_ url: URL) async -> URL {
        guard Platform.isTikTokShortLink(url) else { return url }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 15
        if let (_, response) = try? await URLSession.shared.data(for: request), let final = response.url {
            return final
        }
        return url
    }
}
