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

    var task: Task<Void, Never>?
    var onStateChange: (() -> Void)?

    var isRunning: Bool { task != nil }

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
        state = .queued
    }

    func appendLog(_ line: String) {
        log.append(line)
        if log.count > 400 { log.removeFirst(log.count - 400) }
    }
}
