import Foundation

enum AudioFormat: String, CaseIterable, Identifiable, Sendable {
    case mp3, m4a, opus, flac, wav, original

    var id: String { rawValue }

    var label: String {
        switch self {
        case .mp3: "MP3"
        case .m4a: "M4A (AAC)"
        case .opus: "Opus"
        case .flac: "FLAC"
        case .wav: "WAV"
        case .original: "Original (no re-encode)"
        }
    }

    /// Value for yt-dlp's `--audio-format`.
    var ytdlpFormat: String { self == .original ? "best" : rawValue }

    /// The extension yt-dlp will produce, when it's known up front.
    var fileExtension: String? { self == .original ? nil : rawValue }

    /// yt-dlp can't embed thumbnails into WAV files.
    var supportsEmbeddedArtwork: Bool { self != .wav }

    /// Formats where AudioGrab can attach official album art with ffmpeg.
    var supportsCoverViaFFmpeg: Bool { [.mp3, .m4a, .flac].contains(self) }
}

enum MP3Quality: String, CaseIterable, Identifiable, Sendable {
    case best, k320, k256, k192, k128

    var id: String { rawValue }

    var label: String {
        switch self {
        case .best: "Best (VBR)"
        case .k320: "320 kbps"
        case .k256: "256 kbps"
        case .k192: "192 kbps"
        case .k128: "128 kbps"
        }
    }

    /// Value for yt-dlp's `--audio-quality`.
    var ytdlpValue: String {
        switch self {
        case .best: "0"
        case .k320: "320K"
        case .k256: "256K"
        case .k192: "192K"
        case .k128: "128K"
        }
    }
}

/// Browsers yt-dlp can read cookies from (`--cookies-from-browser`).
enum CookieBrowser: String, CaseIterable, Identifiable, Sendable {
    case none, safari, chrome, firefox, brave, edge, chromium, opera, vivaldi

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: "Don't use cookies"
        case .safari: "Safari"
        case .chrome: "Google Chrome"
        case .firefox: "Firefox"
        case .brave: "Brave"
        case .edge: "Microsoft Edge"
        case .chromium: "Chromium"
        case .opera: "Opera"
        case .vivaldi: "Vivaldi"
        }
    }
}
