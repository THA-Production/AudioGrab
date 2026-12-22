import SwiftUI

/// The services AudioGrab knows about. Anything else is handed to yt-dlp as-is,
/// which supports well over a thousand sites.
enum Platform: String, CaseIterable, Identifiable, Sendable {
    case youtube, instagram, tiktok, spotify, appleMusic, soundcloud, other, file

    var id: String { rawValue }

    /// Platforms shown on the empty-state screen.
    static let featured: [Platform] = [.youtube, .tiktok, .instagram, .spotify, .appleMusic, .soundcloud]

    var displayName: String {
        switch self {
        case .youtube: "YouTube"
        case .instagram: "Instagram"
        case .tiktok: "TikTok"
        case .spotify: "Spotify"
        case .appleMusic: "Apple Music"
        case .soundcloud: "SoundCloud"
        case .other: "Web"
        case .file: "File"
        }
    }

    var symbol: String {
        switch self {
        case .youtube: "play.rectangle.fill"
        case .instagram: "camera.fill"
        case .tiktok: "music.note"
        case .spotify: "dot.radiowaves.left.and.right"
        case .appleMusic: "music.quarternote.3"
        case .soundcloud: "cloud.fill"
        case .other: "link"
        case .file: "waveform"
        }
    }

    var gradient: [Color] {
        switch self {
        case .youtube: [Color(red: 1.0, green: 0.25, blue: 0.25), Color(red: 0.78, green: 0.0, blue: 0.05)]
        case .instagram: [Color(red: 0.99, green: 0.62, blue: 0.2), Color(red: 0.86, green: 0.16, blue: 0.52), Color(red: 0.49, green: 0.23, blue: 0.86)]
        case .tiktok: [Color(red: 0.16, green: 0.84, blue: 0.86), Color(red: 0.08, green: 0.08, blue: 0.11)]
        case .spotify: [Color(red: 0.17, green: 0.82, blue: 0.4), Color(red: 0.07, green: 0.55, blue: 0.25)]
        case .appleMusic: [Color(red: 1.0, green: 0.36, blue: 0.47), Color(red: 0.96, green: 0.13, blue: 0.27)]
        case .soundcloud: [Color(red: 1.0, green: 0.6, blue: 0.1), Color(red: 1.0, green: 0.33, blue: 0.0)]
        case .other: [Color(white: 0.6), Color(white: 0.4)]
        case .file: [Color(red: 0.36, green: 0.55, blue: 0.98), Color(red: 0.25, green: 0.33, blue: 0.85)]
        }
    }

    /// Spotify and Apple Music streams are DRM-protected, so AudioGrab reads the track
    /// details from the link and downloads the matching audio from YouTube instead.
    var needsMatching: Bool { self == .spotify || self == .appleMusic }

    /// What kind of Instagram page a link points to. Only posts, reels and stories carry audio
    /// AudioGrab can save; Instagram's "sound" pages and profiles aren't downloadable.
    enum InstagramKind: Sendable { case post, story, soundPage, profile }

    static func instagramKind(of url: URL) -> InstagramKind {
        let parts = url.path.lowercased().split(separator: "/").map(String.init)
        if parts.contains("audio") { return .soundPage }            // /reels/audio/<id>/, /explore/audio/<id>/
        guard let first = parts.first else { return .profile }
        if ["p", "reel", "reels", "tv"].contains(first) { return parts.count >= 2 ? .post : .profile }
        if first == "stories" { return parts.count >= 3 ? .story : .profile }
        if first == "share", parts.count >= 2 { return .post }       // instagram.com/share/reel/<id>
        // /<username>/reel/<id>/ and /<username>/p/<id>/ are also valid post links.
        if parts.count >= 3, ["p", "reel", "tv"].contains(parts[1]) { return .post }
        return .profile
    }

    enum TikTokKind: Sendable { case video, sound }

    static func tiktokKind(of url: URL) -> TikTokKind {
        url.path.lowercased().contains("/music/") ? .sound : .video
    }

    /// vm.tiktok.com/…, vt.tiktok.com/…, tiktok.com/t/…: share links that redirect somewhere else.
    static func isTikTokShortLink(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return host.hasPrefix("vm.") || host.hasPrefix("vt.") || url.path.lowercased().hasPrefix("/t/")
    }

    static func detect(_ url: URL) -> Platform {
        guard let host = url.host?.lowercased() else { return .other }
        func matches(_ domains: String...) -> Bool {
            domains.contains { host == $0 || host.hasSuffix("." + $0) }
        }
        if matches("youtube.com", "youtu.be", "youtube-nocookie.com") { return .youtube }
        if matches("instagram.com", "instagr.am") { return .instagram }
        if matches("tiktok.com") { return .tiktok }
        if matches("spotify.com", "spotify.link") { return .spotify }
        if matches("music.apple.com") { return .appleMusic }
        if matches("soundcloud.com") { return .soundcloud }
        return .other
    }
}

/// Pulls every usable link out of arbitrary pasted or dropped text.
enum LinkParser {
    static func urls(in text: String) -> [URL] {
        var result: [URL] = []
        var seen = Set<String>()
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'<>"))

        for raw in text.components(separatedBy: separators) where !raw.isEmpty {
            var token = raw.trimmingCharacters(in: CharacterSet(charactersIn: "()[]{},;"))

            // spotify:track:ID URIs from the desktop client's "Copy Spotify URI".
            if token.lowercased().hasPrefix("spotify:") {
                let parts = token.split(separator: ":")
                guard parts.count == 3 else { continue }
                token = "https://open.spotify.com/\(parts[1])/\(parts[2])"
            }

            let lower = token.lowercased()
            let hasScheme = lower.hasPrefix("http://") || lower.hasPrefix("https://")
            if !hasScheme { token = "https://" + token }

            let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? token
            guard let url = URL(string: token) ?? URL(string: encoded),
                  let host = url.host, host.contains(".") else { continue }
            // Without a scheme, only accept hosts we recognise so plain words aren't treated as links.
            if !hasScheme && Platform.detect(url) == .other { continue }
            if seen.insert(url.absoluteString).inserted { result.append(url) }
        }
        return result
    }
}
