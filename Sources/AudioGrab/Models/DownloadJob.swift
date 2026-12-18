import Foundation

enum JobState: Equatable {
    case queued
    case resolving
    case searching
    case downloading
    case processing(String)
    case tagging
    case finished
    case skipped
    case failed(String)
    case cancelled

    var isActive: Bool {
        switch self {
        case .resolving, .searching, .downloading, .processing, .tagging: true
        default: false
        }
    }

    var isFinal: Bool {
        switch self {
        case .finished, .skipped, .failed, .cancelled: true
        default: false
        }
    }

    var canRetry: Bool {
        switch self {
        case .failed, .cancelled: true
        default: false
        }
    }
}

/// One row in the queue: either a link yt-dlp downloads directly, or a single
/// Spotify / Apple Music track that gets matched on YouTube.
@MainActor
final class DownloadJob: ObservableObject, Identifiable {
    enum Source {
        case link(URL)
        case track(TrackInfo)
    }

    let id = UUID()
    let platform: Platform
    let sourceURL: URL
    /// Album or playlist name, for tracks that came from a collection.
    let groupName: String?
    private(set) var source: Source

    @Published var title: String
    @Published var subtitle: String
    @Published var state: JobState = .queued {
        didSet { if state != oldValue { onStateChange?() } }
    }
    /// 0...1, or nil while the amount of work is unknown.
    @Published var progress: Double?
    @Published var detail = ""
    @Published var matchedTitle: String?
    @Published var outputFiles: [URL] = []
    @Published private(set) var log: [String] = []

    /// Set for an Instagram sound-page link: the user can type the song name instead.
    @Published var needsSongName = false

    // Stem separation happens after the download, as a second step on the same row.
    @Published var isSplittingStems = false
    @Published var stemStatus = ""
    @Published var stemProgress: Double?
    @Published var stemError: String?
    @Published var stemFolders: [URL] = []

    var task: Task<Void, Never>?
    var stemTask: Task<Void, Never>?
    var onStateChange: (() -> Void)?

    /// True while the download itself is in progress (stem splitting doesn't count).
    var isDownloading: Bool { task != nil }
    var isRunning: Bool { task != nil || isSplittingStems }

    var canSplitStems: Bool {
        (state == .finished || state == .skipped) && !isSplittingStems && !audioFiles.isEmpty
    }

    /// Audio formats stems can be made from.
    static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "opus", "ogg", "flac", "wav", "aif", "aiff", "caf", "webm", "mka"]

    /// True for a song the user dropped in (not downloaded by AudioGrab): it is never moved, only copied.
    var isDroppedFile = false

    /// The downloaded files that stems can be made from.
    var audioFiles: [URL] {
        outputFiles.filter {
            Self.audioExtensions.contains($0.pathExtension.lowercased()) && FileManager.default.fileExists(atPath: $0.path)
        }
    }

    init(link: URL, platform: Platform) {
        self.platform = platform
        self.sourceURL = link
        self.groupName = nil
        self.source = .link(link)
        self.title = link.absoluteString
        self.subtitle = platform.displayName
    }

    init(track: TrackInfo, platform: Platform, sourceURL: URL, groupName: String?) {
        self.platform = platform
        self.sourceURL = sourceURL
        self.groupName = groupName
        self.source = .track(track)
        self.title = track.title
        self.subtitle = track.artistLine.isEmpty ? platform.displayName : track.artistLine
    }

    func update(track: TrackInfo) {
        source = .track(track)
        title = track.title
        if !track.artistLine.isEmpty { subtitle = track.artistLine }
    }

    func resetForRetry() {
        progress = nil
        detail = ""
        matchedTitle = nil
        outputFiles = []
        stemError = nil
        stemFolders = []
        needsSongName = false
        state = .queued
    }

    func appendLog(_ line: String) {
        log.append(line)
        if log.count > 400 { log.removeFirst(log.count - 400) }
    }
}
