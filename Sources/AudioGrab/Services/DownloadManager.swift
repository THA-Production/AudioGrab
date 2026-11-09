import AppKit
import Foundation

private enum DownloadError: LocalizedError {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let message):
            return message
        }
    }
}

/// Collects the parts of yt-dlp's output we need after it exits.
@MainActor
private final class OutputCollector {
    var files: [URL] = []
    var lastError: String?
}

/// The download queue.
@MainActor
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()

    @Published private(set) var jobs: [DownloadJob] = []
    /// Bumped whenever any job changes state, so summary views refresh.
    @Published private(set) var revision = 0

    private var settings: AppSettings { .shared }
    private var tools: ToolStatus { .shared }

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    private init() {}

    // MARK: Queue

    var hasRunningJobs: Bool { jobs.contains { $0.isRunning } }

    var hasFinishedJobs: Bool { jobs.contains { $0.state.isFinal } }

    var summary: String {
        let active = jobs.filter { $0.state.isActive }.count
        let queued = jobs.filter { $0.state == .queued }.count
        let done = jobs.filter { $0.state == .finished || $0.state == .skipped }.count
        let failed = jobs.filter { if case .failed = $0.state { return true } else { return false } }.count
        var parts: [String] = []
        if active > 0 { parts.append("\(active) downloading") }
        if queued > 0 { parts.append("\(queued) waiting") }
        if done > 0 { parts.append("\(done) done") }
        if failed > 0 { parts.append("\(failed) failed") }
        return parts.isEmpty ? "Ready" : parts.joined(separator: " · ")
    }

    /// Adds every link found in `text`. Returns how many were added.
    @discardableResult
    func add(text: String) -> Int {
        let urls = LinkParser.urls(in: text)
        for url in urls {
            let job = DownloadJob(link: url, platform: Platform.detect(url))
            register(job)
            jobs.append(job)
        }
        schedule()
        return urls.count
    }

    func schedule() {
        guard tools.isReady else { return }
        var running = jobs.filter { $0.isRunning }.count
        for job in jobs where job.state == .queued && !job.isRunning {
            guard running < settings.maxConcurrent else { break }
            running += 1
            start(job)
        }
    }

    func cancel(_ job: DownloadJob) {
        if let task = job.task {
            task.cancel()
        } else if job.state == .queued {
            job.state = .cancelled
        }
    }

    func cancelAll() {
        jobs.forEach(cancel)
    }

    func retry(_ job: DownloadJob) {
        guard job.state.canRetry, !job.isRunning else { return }
        job.resetForRetry()
        schedule()
    }

    func remove(_ job: DownloadJob) {
        job.task?.cancel()
        jobs.removeAll { $0 === job }
        revision &+= 1
    }

    func clearFinished() {
        jobs.removeAll { $0.state.isFinal && !$0.isRunning }
        revision &+= 1
    }

    private func register(_ job: DownloadJob) {
        job.onStateChange = { [weak self] in self?.revision &+= 1 }
    }

    private func start(_ job: DownloadJob) {
        job.task = Task {
            await self.process(job)
            job.task = nil
            self.revision &+= 1
            self.schedule()
        }
    }

    // MARK: Running a job

    private func process(_ job: DownloadJob) async {
        do {
            switch job.source {
            case .link(let url) where job.platform.needsMatching:
                job.state = .resolving
                job.detail = ""
                let collection = try await MetadataResolver.resolve(url, platform: job.platform)
                try Task.checkCancellation()
                guard !collection.tracks.isEmpty else {
                    throw DownloadError.failed("No tracks found behind this link.")
                }
                if collection.kind == .track, let track = collection.tracks.first {
                    job.update(track: track)
                    try await downloadMatched(job, track: track)
                } else {
                    expand(job, into: collection)
                }
            case .link(let url):
                try await downloadDirect(job, url: url)
            case .track(let track):
                try await downloadMatched(job, track: track)
            }
        } catch {
            job.progress = nil
            if error is CancellationError || Task.isCancelled {
                job.detail = ""
                job.state = .cancelled
            } else {
                job.state = .failed(error.localizedDescription)
            }
        }
    }

    /// Replaces an album/playlist row with one row per track.
    private func expand(_ job: DownloadJob, into collection: ResolvedCollection) {
        guard let index = jobs.firstIndex(where: { $0 === job }) else { return }
        let trackJobs = collection.tracks.map {
            DownloadJob(track: $0, platform: job.platform, sourceURL: job.sourceURL, groupName: collection.name)
        }
        trackJobs.forEach(register)
        jobs.replaceSubrange(index...index, with: trackJobs)
        revision &+= 1
    }

    /// YouTube, TikTok, Instagram, SoundCloud, ...: yt-dlp downloads the link itself.
    private func downloadDirect(_ job: DownloadJob, url: URL) async throws {
        job.state = .downloading
        job.detail = "Starting…"
        let directory = settings.outputFolder
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var template = settings.filenameTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        if template.isEmpty { template = AppSettings.defaultTemplate }
        if !template.contains("%(ext)") { template += ".%(ext)s" }

        let request = YTDLPRequest(
            target: url.absoluteString,
            outputDirectory: directory,
            outputTemplate: template,
            allowPlaylists: settings.downloadPlaylists,
            embedThumbnail: settings.embedThumbnail && settings.format.supportsEmbeddedArtwork)
        let result = try await runYTDLP(request, for: job, matching: false)

        guard !result.files.isEmpty else {
            throw DownloadError.failed(result.errorMessage ?? "yt-dlp didn't produce a file (exit code \(result.status)).")
        }
        var note = result.files.count == 1 ? result.files[0].lastPathComponent : "\(result.files.count) files saved"
        if result.status != 0 { note += " · some items failed" }
        finish(job, files: result.files, note: note)
    }

    /// Spotify / Apple Music: find the song on YouTube, download it, then tag it properly.
    private func downloadMatched(_ job: DownloadJob, track original: TrackInfo) async throws {
        var track = original
        if track.artworkURL == nil, track.spotifyID != nil {
            job.state = .resolving
            track = await MetadataResolver.enrich(track)
            job.update(track: track)
        }

        var directory = settings.outputFolder
        if settings.collectionSubfolders, let group = job.groupName {
            directory.appendPathComponent(FileNamer.sanitize(group), isDirectory: true)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let format = settings.format
        let baseName = FileNamer.sanitize(track.displayName)
        if let ext = format.fileExtension {
            let existing = directory.appendingPathComponent(baseName).appendingPathExtension(ext)
            if FileManager.default.fileExists(atPath: existing.path) {
                job.outputFiles = [existing]
                job.detail = "Already in your library"
                job.state = .skipped
                return
            }
        }

        let useOfficialCover = settings.embedThumbnail && track.artworkURL != nil && format.supportsCoverViaFFmpeg
        let fallbackRequest = YTDLPRequest(
            target: "ytsearch1:" + track.searchQuery,
            outputDirectory: directory,
            outputTemplate: FileNamer.escapeTemplate(baseName) + ".%(ext)s",
            allowPlaylists: true,
            embedThumbnail: settings.embedThumbnail && !useOfficialCover && format.supportsEmbeddedArtwork)

        job.state = .searching
        job.detail = ""
        var outcome: YTDLPResult?

        // Prefer a result whose length matches the original, which skips music videos with long intros.
        if let duration = track.durationSeconds, duration > 0 {
            let tolerance = max(10, duration * 0.08)
            var filtered = fallbackRequest
            filtered.target = "ytsearch6:" + track.searchQuery
            filtered.matchFilter = "duration >= \(Int(duration - tolerance)) & duration <= \(Int(duration + tolerance))"
            filtered.maxDownloads = 1
            outcome = try await runYTDLP(filtered, for: job, matching: true)
        }
        if outcome?.files.isEmpty ?? true {
            job.state = .searching
            outcome = try await runYTDLP(fallbackRequest, for: job, matching: true)
        }
        guard let result = outcome, let file = result.files.first else {
            throw DownloadError.failed(outcome?.errorMessage ?? "No matching audio found on YouTube.")
        }

        job.state = .tagging
        job.progress = nil
        if let ffmpeg = tools.ffmpeg {
            let warning = await Tagger.apply(
                track, to: file, ffmpeg: ffmpeg, artwork: useOfficialCover ? track.artworkURL : nil)
            if let warning { job.appendLog("Tagging failed: \(warning)") }
        }
        finish(job, files: [file], note: file.lastPathComponent)
    }

    private func finish(_ job: DownloadJob, files: [URL], note: String) {
        job.outputFiles = files
        job.progress = nil
        job.detail = note
        job.state = .finished
    }

    // MARK: yt-dlp

    private func runYTDLP(_ request: YTDLPRequest, for job: DownloadJob, matching: Bool) async throws -> YTDLPResult {
        guard let ytdlp = tools.ytdlp else {
            throw DownloadError.failed("yt-dlp isn't installed — see Settings › Tools.")
        }
        let options = YTDLP.Options(
            format: settings.format,
            mp3Quality: settings.mp3Quality,
            cookies: settings.cookieBrowser,
            ffmpegDirectory: tools.ffmpeg?.deletingLastPathComponent())
        let arguments = YTDLP.arguments(for: request, options: options)
        job.appendLog("$ yt-dlp " + arguments.map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: " "))

        let collector = OutputCollector()
        let directory = request.outputDirectory
        let status = try await ProcessRunner.run(
            executable: ytdlp, arguments: arguments, environment: ToolLocator.environment()
        ) { line, isError in
            await MainActor.run {
                DownloadManager.apply(line, isError: isError, to: job, collector: collector,
                                      matching: matching, directory: directory)
            }
        }
        return YTDLPResult(status: status, files: collector.files, errorMessage: collector.lastError)
    }

    private static func apply(
        _ line: String, isError: Bool, to job: DownloadJob, collector: OutputCollector,
        matching: Bool, directory: URL
    ) {
        switch YTDLP.parse(line) {
        case let .progress(fraction, speed, eta, item, itemCount):
            if job.state != .downloading { job.state = .downloading }
            job.progress = fraction
            var parts: [String] = []
            if !matching, let item, let itemCount, itemCount > 1 { parts.append("Item \(item) of \(itemCount)") }
            if let fraction { parts.append("\(Int(fraction * 100))%") }
            if let speed, speed > 0 { parts.append(byteFormatter.string(fromByteCount: Int64(speed)) + "/s") }
            if let eta, eta.isFinite, eta >= 0 { parts.append(formatDuration(eta) + " left") }
            job.detail = parts.joined(separator: " · ")
        case .postprocessing(let name):
            job.progress = nil
            job.state = .processing(YTDLP.describe(postprocessor: name))
        case .title(let title):
            if matching {
                job.matchedTitle = title
            } else {
                job.title = title
            }
        case .file(let path):
            let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : directory.appendingPathComponent(path)
            collector.files.append(url)
        case .error(let message):
            collector.lastError = message
            job.appendLog(line)
        case .other(let text):
            if !text.isEmpty { job.appendLog(text) }
        }
    }

    private static func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds)
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Finder helpers

extension DownloadJob {
    func revealInFinder() {
        let existing = outputFiles.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(existing)
    }

    func openFile() {
        guard let file = outputFiles.first, FileManager.default.fileExists(atPath: file.path) else { return }
        NSWorkspace.shared.open(file)
    }
}
