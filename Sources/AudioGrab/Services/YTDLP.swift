import Foundation

/// One yt-dlp invocation.
struct YTDLPRequest: Sendable {
    /// A URL, or a search such as `ytsearch1:Artist - Title`.
    var target: String
    var outputDirectory: URL
    var outputTemplate: String
    var allowPlaylists: Bool
    var embedThumbnail: Bool
    var matchFilter: String?
    var maxDownloads: Int?
}

struct YTDLPResult {
    var status: Int32
    var files: [URL]
    var errorMessage: String?
    /// Files yt-dlp began writing (for example the video of a post whose audio couldn't be extracted).
    var started: [URL] = []
}

/// What a single line of yt-dlp output means for the UI.
enum YTDLPEvent {
    case progress(fraction: Double?, speed: Double?, eta: Double?, item: Int?, itemCount: Int?)
    case postprocessing(String)
    case title(String)
    case file(String)
    case destination(String)
    case error(String)
    case other(String)
}

enum YTDLP {
    struct Options: Sendable {
        var format: AudioFormat
        var mp3Quality: MP3Quality
        var cookies: CookieBrowser
        var ffmpegDirectory: URL?
    }

    // Markers for our own machine-readable output lines.
    private static let progressMarker = "AGPROG "
    private static let postMarker = "AGPOST "
    private static let titleMarker = "AGTITLE "
    private static let fileMarker = "AGFILE "
    private static let destMarker = "AGDEST "

    static func arguments(for request: YTDLPRequest, options: Options) -> [String] {
        var args: [String] = [
            "--ignore-config",
            "--newline",
            "--progress",
            "--no-simulate",
            "--no-mtime",
            "--progress-template",
            "download:\(progressMarker)%(progress.downloaded_bytes)s %(progress.total_bytes)s %(progress.total_bytes_estimate)s %(progress.speed)s %(progress.eta)s %(info.playlist_index)s %(info.n_entries)s",
            "--progress-template", "postprocess:\(postMarker)%(progress.postprocessor)s",
            "--print", "before_dl:\(titleMarker)%(title)s",
            "--print", "after_move:\(fileMarker)%(filepath)s",
            "--print", "before_dl:\(destMarker)%(filename)s",
            "--extract-audio",
            "--audio-format", options.format.ytdlpFormat,
            "--audio-quality", options.format == .mp3 ? options.mp3Quality.ytdlpValue : "0",
            "--embed-metadata",
            "--paths", request.outputDirectory.path,
            "--output", request.outputTemplate,
        ]
        if request.embedThumbnail {
            args += ["--embed-thumbnail", "--convert-thumbnails", "jpg"]
        }
        if !request.allowPlaylists {
            args.append("--no-playlist")
        }
        if let filter = request.matchFilter {
            args += ["--match-filters", filter]
        }
        if let maxDownloads = request.maxDownloads {
            args += ["--max-downloads", String(maxDownloads)]
        }
        if options.cookies != .none {
            args += ["--cookies-from-browser", options.cookies.rawValue]
        }
        if let ffmpegDirectory = options.ffmpegDirectory {
            args += ["--ffmpeg-location", ffmpegDirectory.path]
        }
        args += ["--", request.target]
        return args
    }

    static func parse(_ line: String) -> YTDLPEvent {
        if line.hasPrefix(progressMarker) {
            let fields = line.dropFirst(progressMarker.count).split(separator: " ").map { Double(String($0)) }
            func field(_ index: Int) -> Double? { index < fields.count ? fields[index] : nil }
            let downloaded = field(0)
            let total = field(1) ?? field(2)
            var fraction: Double?
            if let downloaded, let total, total > 0 { fraction = min(1, downloaded / total) }
            return .progress(
                fraction: fraction,
                speed: field(3),
                eta: field(4),
                item: field(5).flatMap { $0.isFinite ? Int($0) : nil },
                itemCount: field(6).flatMap { $0.isFinite ? Int($0) : nil })
        }
        if line.hasPrefix(postMarker) { return .postprocessing(String(line.dropFirst(postMarker.count))) }
        if line.hasPrefix(titleMarker) { return .title(String(line.dropFirst(titleMarker.count))) }
        if line.hasPrefix(fileMarker) { return .file(String(line.dropFirst(fileMarker.count))) }
        if line.hasPrefix(destMarker) { return .destination(String(line.dropFirst(destMarker.count))) }
        if line.hasPrefix("ERROR:") { return .error(friendlyError(line)) }
        return .other(line)
    }

    static func describe(postprocessor: String) -> String {
        switch postprocessor {
        case "ExtractAudio": "Converting audio…"
        case "EmbedThumbnail", "ThumbnailsConvertor": "Adding cover art…"
        case "Metadata": "Writing tags…"
        case "MoveFiles", "MoveFilesAfterDownload": "Finishing…"
        default: "Processing…"
        }
    }

    /// True when yt-dlp failed because it couldn't read the chosen browser's cookies (not because of the link).
    static func isCookieProblem(_ text: String) -> Bool {
        let lower = text.lowercased()
        guard lower.contains("cookie") else { return false }
        return ["could not find", "cookies database", "cookie database", "decrypt", "keychain", "not permitted", "permission denied", "unable to read"]
            .contains { lower.contains($0) }
    }

    /// Turns yt-dlp's error lines into something a person can act on.
    private static func friendlyError(_ line: String) -> String {
        var message = line.replacingOccurrences(of: "ERROR: ", with: "")
        // Drop the "[extractor] id: " prefix.
        if message.hasPrefix("["), let close = message.firstIndex(of: "]") {
            message = String(message[message.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            if let colon = message.firstIndex(of: ":"), message.distance(from: message.startIndex, to: colon) < 40,
               !message[..<colon].contains(" ") {
                message = String(message[message.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        let lower = message.lowercased()
        if isCookieProblem(lower) {
            return "AudioGrab couldn't read your browser's cookies (\(message)). Choose another browser, or “Don't use cookies”, in Settings › Accounts."
        }
        if lower.contains("no working app info") {
            return "TikTok isn't letting AudioGrab read this kind of link. Paste the link of a video instead (for a sound page, a video that uses the sound)."
        }
        if lower.contains("unable to obtain file audio codec") || lower.contains("does not contain any stream") {
            return "This post has no audio track (it's a silent video), so there's nothing to save."
        }
        if lower.contains("empty media response") || lower.contains("logged-in") || lower.contains("logged in")
            || lower.contains("private") || lower.contains("restricted") {
            return message + " — You may need to be signed in: Settings › Accounts › Use cookies from your browser."
        }
        if lower.contains("sign in") || lower.contains("login") || lower.contains("log in")
            || lower.contains("cookies") || lower.contains("rate-limit") || lower.contains("not a bot") {
            message += " — Try Settings › Accounts › Use cookies from your browser."
        } else if lower.contains("ffmpeg") || lower.contains("ffprobe") {
            message += " — Check that ffmpeg is installed (Settings › Tools)."
        } else if lower.contains("unsupported url") {
            message = "This link isn't supported."
        }
        return message
    }
}
