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
    var started: [URL] = []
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

    /// Songs dragged into the window: no download, just split them into stems.
    func addDroppedAudio(_ urls: [URL]) {
        let files = urls.filter { $0.isFileURL && !$0.hasDirectoryPath }
        guard !files.isEmpty else { return }
        guard settings.stemsEnabled else {
            presentAlert("Stem separation is off", "Turn on the Stems switch at the bottom of the window, then drop the song again.")
            return
        }
        let audio = files.filter { DownloadJob.audioExtensions.contains($0.pathExtension.lowercased()) }
        guard !audio.isEmpty else {
            presentAlert("That isn't an audio file", "Drop audio files such as MP3, M4A, WAV or FLAC to split them into vocals, drums, bass and other.")
            return
        }
        var added: [DownloadJob] = []
        for file in audio {
            let job = DownloadJob(link: file, platform: .file)
            job.title = file.deletingPathExtension().lastPathComponent
            job.subtitle = "Dropped file"
            job.isDroppedFile = true
            register(job)
            job.outputFiles = [file]
            job.detail = "Ready to split"
            job.state = .finished
            jobs.append(job)
            added.append(job)
        }
        revision &+= 1
        splitDropped(added)
    }

    private func splitDropped(_ added: [DownloadJob]) {
        let engine = StemEngine.shared
        if engine.isReady {
            added.forEach(enqueueStems)
            return
        }
        guard StemEngine.isSupportedMac else {
            presentAlert("Stem separation needs Apple Silicon", "The separation engine (PyTorch) doesn't run on Intel Macs.")
            return
        }
        guard !engine.isInstalling else {
            presentAlert("The stem engine is still installing", "Watch its progress in Settings › General, then drop the song again.")
            return
        }
        let alert = NSAlert()
        alert.messageText = "Install the stem separation engine?"
        alert.informativeText = "AudioGrab downloads Demucs, an open-source AI model that runs on your Mac. It's about 600 MB, is only downloaded once, and lives in Application Support (you can remove it in Settings)."
        alert.addButton(withTitle: "Install and Split")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        for job in added {
            job.isSplittingStems = true
            job.stemError = nil
            job.stemStatus = "Installing the stem engine…"
        }
        Task {
            await engine.installAndWait()
            for job in added where job.isSplittingStems {   // skip any the user cancelled meanwhile
                job.isSplittingStems = false
                if engine.isReady {
                    self.enqueueStems(job)
                } else if case .failed(let message) = engine.status {
                    job.stemError = "Couldn't install the stem engine: \(message)"
                }
            }
            self.revision &+= 1
        }
    }

    /// Typed text that isn't a link: look the song up by name on YouTube.
    func addSearch(_ query: String) {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let encoded = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? text
        let source = URL(string: "https://www.youtube.com/results?search_query=\(encoded)") ?? URL(string: "https://www.youtube.com")!
        let track = TrackInfo(title: text, artists: [], isFreeText: true)
        let job = DownloadJob(track: track, platform: .youtube, sourceURL: source, groupName: nil)
        job.subtitle = "Song search"
        register(job)
        jobs.append(job)
        schedule()
    }

    /// For a link that can't be read (an Instagram sound page): ask for the song name and search for it.
    func promptSongName(for job: DownloadJob) {
        let alert = NSAlert()
        alert.messageText = "Search by song name"
        alert.informativeText = "Type the song name (and the artist, if you know it) shown on the page. AudioGrab finds the full song on YouTube and saves it with tags."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        field.placeholderString = "e.g. Artist – Song title"
        alert.accessoryView = field
        alert.addButton(withTitle: "Search")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        searchByName(job, query: field.stringValue)
    }

    func searchByName(_ job: DownloadJob, query: String) {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !job.isRunning else { return }
        job.update(track: TrackInfo(title: text, artists: [], isFreeText: true))
        job.subtitle = "Song search"
        job.resetForRetry()
        schedule()
    }

    func schedule() {
        guard tools.isReady else { return }
        var running = jobs.filter { $0.isDownloading }.count
        for job in jobs where job.state == .queued && !job.isRunning {
            guard running < settings.maxConcurrent else { break }
            running += 1
            start(job)
        }
    }

    func cancel(_ job: DownloadJob) {
        if job.isSplittingStems {
            cancelStems(job)
            return
        }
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
        if job.isSplittingStems { cancelStems(job) }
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
                // Short TikTok share links hide whether they lead to a video or a sound: look.
                let tiktokTarget: URL? = job.platform == .tiktok ? await TikTokLinks.expand(url) : nil
                if job.platform == .instagram, Platform.instagramKind(of: url) == .soundPage {
                    try await downloadInstagramSound(job, page: url)
                } else if let tiktokTarget, Platform.tiktokKind(of: tiktokTarget) == .sound {
                    try await downloadTikTokSound(job, page: tiktokTarget)
                } else {
                    try Self.checkInstagram(url, platform: job.platform)
                    try await downloadDirect(job, url: url)
                }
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
        if job.platform == .instagram && template == AppSettings.defaultTemplate {
            // Instagram titles are mostly "Video by <account>", so two reels from one account would
            // share a name and the second would be skipped as "already downloaded". Add the post ID.
            template = "%(title).100B [%(id)s].%(ext)s"
        }
        if !template.contains("%(ext)") { template += ".%(ext)s" }

        let request = YTDLPRequest(
            target: url.absoluteString,
            outputDirectory: directory,
            outputTemplate: template,
            allowPlaylists: settings.downloadPlaylists,
            embedThumbnail: settings.embedThumbnail && settings.format.supportsEmbeddedArtwork)
        let startedAt = Date()
        let result = try await runYTDLP(request, for: job, matching: false)

        guard !result.files.isEmpty else {
            discardLeftovers(result.started, since: startedAt, job: job)
            throw DownloadError.failed(result.errorMessage ?? "yt-dlp didn't produce a file (exit code \(result.status)).")
        }
        var note = result.files.count == 1 ? result.files[0].lastPathComponent : "\(result.files.count) files saved"
        if result.status != 0 { note += " · some items failed" }
        finish(job, files: result.files, note: note)
    }

    /// An Instagram sound page: read the audio file the page's own player loads, then save it.
    private func downloadInstagramSound(_ job: DownloadJob, page: URL) async throws {
        job.state = .resolving
        job.detail = "Opening the sound page…"
        let sound = await InstagramSoundResolver.resolve(page)
        try Task.checkCancellation()
        guard let sound else {
            job.needsSongName = true
            throw DownloadError.failed("Instagram doesn't show this sound to visitors who aren't logged in, so AudioGrab can't get it. Click “Search by song name” and type the song shown on the page, or paste the link of a reel that uses the sound.")
        }

        let soundID = page.path.split(separator: "/").last.map(String.init) ?? "sound"
        let baseName = FileNamer.sanitize(sound.account.map { "\($0) - Original audio [\(soundID)]" } ?? "Instagram audio [\(soundID)]")
        job.title = baseName
        job.subtitle = "Instagram sound"
        job.appendLog("Sound file: \(sound.mediaURL.host ?? "") (\(sound.duration.map { String(Int($0)) + "s" } ?? "length unknown"))")

        job.state = .downloading
        job.detail = "Starting…"
        let directory = settings.outputFolder
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let request = YTDLPRequest(
            target: sound.mediaURL.absoluteString,
            outputDirectory: directory,
            outputTemplate: FileNamer.escapeTemplate(baseName) + ".%(ext)s",
            allowPlaylists: false,
            embedThumbnail: false)
        let startedAt = Date()
        let result = try await runYTDLP(request, for: job, matching: true) // matching: keep our own title
        guard let file = result.files.first else {
            discardLeftovers(result.started, since: startedAt, job: job)
            throw DownloadError.failed(result.errorMessage ?? "yt-dlp didn't produce a file (exit code \(result.status)).")
        }

        if let ffmpeg = tools.ffmpeg {
            let info = TrackInfo(title: sound.account == nil ? "Instagram audio" : "Original audio",
                                 artists: sound.account.map { [$0] } ?? [])
            _ = await Tagger.apply(info, to: file, ffmpeg: ffmpeg, artwork: nil)
        }
        let length = sound.duration.map { " · \(Self.formatDuration($0))" } ?? ""
        finish(job, files: [file], note: "Instagram sound\(length)")
    }

    /// A TikTok sound page: open it, take the first video that uses the sound, and save that video's audio.
    private func downloadTikTokSound(_ job: DownloadJob, page: URL) async throws {
        job.state = .resolving
        job.detail = "Opening the sound page…"
        // The share link carries the sharer's ids in its query: the page doesn't need them.
        var parts = URLComponents(url: page, resolvingAgainstBaseURL: false)
        parts?.query = nil
        parts?.fragment = nil
        let clean = parts?.url ?? page

        let sound = await TikTokSoundResolver.resolve(clean)
        try Task.checkCancellation()
        guard let sound else {
            job.needsSongName = true
            throw DownloadError.failed("Couldn't read this TikTok sound page. Try again, or paste the link of a video that uses the sound, or click “Search by song name”.")
        }

        let baseName = FileNamer.sanitize(sound.name.isEmpty ? "TikTok sound" : sound.name)
        job.title = baseName
        job.subtitle = "TikTok sound"
        job.appendLog("Using the first video that uses this sound: \(sound.videoURL.absoluteString)")

        job.state = .downloading
        job.detail = "Starting…"
        let directory = settings.outputFolder
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let request = YTDLPRequest(
            target: sound.videoURL.absoluteString,
            outputDirectory: directory,
            outputTemplate: FileNamer.escapeTemplate(baseName) + ".%(ext)s",
            allowPlaylists: false,
            embedThumbnail: false)
        let startedAt = Date()
        let result = try await runYTDLP(request, for: job, matching: true) // matching: keep our own title
        guard let file = result.files.first else {
            discardLeftovers(result.started, since: startedAt, job: job)
            throw DownloadError.failed(result.errorMessage ?? "yt-dlp didn't produce a file (exit code \(result.status)).")
        }

        if let ffmpeg = tools.ffmpeg {
            // "PlaqueBoyMax - original sound": the creator first, then the sound's name.
            var tags = TrackInfo(title: sound.name, artists: [])
            if let dash = sound.name.range(of: " - ") {
                tags.artists = [String(sound.name[..<dash.lowerBound])]
                tags.title = String(sound.name[dash.upperBound...])
            }
            _ = await Tagger.apply(tags, to: file, ffmpeg: ffmpeg, artwork: nil)
        }
        finish(job, files: [file], note: "TikTok sound · audio of the first video that uses it")
    }

    /// Instagram's "sound" pages and profiles can't be downloaded: say what to do instead.
    private static func checkInstagram(_ url: URL, platform: Platform) throws {
        guard platform == .instagram else { return }
        switch Platform.instagramKind(of: url) {
        case .soundPage:
            throw DownloadError.failed("Instagram sound pages need a login, so AudioGrab can't read them. Click “Search by song name” and type the song shown on the page, or paste the link of a reel that uses the sound.")
        case .profile:
            throw DownloadError.failed("This is an Instagram profile, not a post. Paste the link of a reel or post (or a story) to save its audio.")
        case .post, .story:
            break
        }
    }

    /// Removes files a failed download left behind (such as the video of a silent post).
    private func discardLeftovers(_ files: [URL], since startedAt: Date, job: DownloadJob) {
        let fileManager = FileManager.default
        var doomed: [URL] = []
        for file in files {
            let base = file.deletingPathExtension()
            doomed.append(file)
            doomed.append(URL(fileURLWithPath: file.path + ".part"))
            doomed.append(URL(fileURLWithPath: file.path + ".ytdl"))
            for ext in ["jpg", "jpeg", "png", "webp"] { doomed.append(base.appendingPathExtension(ext)) }
        }
        for file in doomed where fileManager.fileExists(atPath: file.path) {
            // Only what this download created: never a file that was already in the folder.
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            guard modified >= startedAt.addingTimeInterval(-2) else { continue }
            do {
                try fileManager.removeItem(at: file)
                job.appendLog("Removed leftover file: \(file.lastPathComponent)")
            } catch {
                job.appendLog("Couldn't remove \(file.lastPathComponent): \(error.localizedDescription)")
            }
        }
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
        var baseName = FileNamer.sanitize(track.displayName)
        if !track.isFreeText, let ext = format.fileExtension {
            var existing = directory.appendingPathComponent(baseName).appendingPathExtension(ext)
            let moved = directory.appendingPathComponent(FileNamer.sanitize("\(baseName) (Stems)"), isDirectory: true)
                .appendingPathComponent(baseName).appendingPathExtension(ext)
            if !FileManager.default.fileExists(atPath: existing.path), FileManager.default.fileExists(atPath: moved.path) {
                existing = moved // the song was moved into its stems folder
            }
            if FileManager.default.fileExists(atPath: existing.path) {
                job.outputFiles = [existing]
                job.detail = "Already in your library"
                job.state = .skipped
                return
            }
        }

        let useOfficialCover = settings.embedThumbnail && track.artworkURL != nil && format.supportsCoverViaFFmpeg
        job.state = .searching
        job.detail = ""
        guard let ytdlp = tools.ytdlp else {
            throw DownloadError.failed("yt-dlp isn't installed — see Settings › Tools.")
        }

        // Find the actual recording: score every candidate instead of trusting the first result,
        // and rather download nothing than the wrong song.
        let match = try await YouTubeMatcher.find(
            for: track, ytdlp: ytdlp, cookies: settings.cookieBrowser,
            onLog: { line in await MainActor.run { job.appendLog(line) } })
        guard let match else {
            throw DownloadError.failed(
                "Couldn't find a confident YouTube match for “\(track.displayName)”, so nothing was saved (better than the wrong song). Try again later, or paste the song's YouTube link.")
        }
        if track.isFreeText {
            // Typed by hand: take the proper name and artist from the video we found.
            let described = YouTubeMatcher.describe(match.candidate)
            track.title = described.title
            track.artists = described.artist.isEmpty ? [] : [described.artist]
            track.isFreeText = false
            job.update(track: track)
            baseName = FileNamer.sanitize(track.displayName)
        }
        let source = "\(match.candidate.channel.isEmpty ? "YouTube" : match.candidate.channel) – \(match.candidate.title)"
        job.appendLog("Using: \(source) (\(match.candidate.id))")

        let request = YTDLPRequest(
            target: "https://www.youtube.com/watch?v=\(match.candidate.id)",
            outputDirectory: directory,
            outputTemplate: FileNamer.escapeTemplate(baseName) + ".%(ext)s",
            allowPlaylists: false,
            embedThumbnail: settings.embedThumbnail && !useOfficialCover && format.supportsEmbeddedArtwork)
        let result = try await runYTDLP(request, for: job, matching: true)
        job.matchedTitle = source
        guard let file = result.files.first else {
            throw DownloadError.failed(result.errorMessage ?? "yt-dlp didn't produce a file (exit code \(result.status)).")
        }

        job.state = .tagging
        job.progress = nil
        if let ffmpeg = tools.ffmpeg {
            let warning = await Tagger.apply(
                track, to: file, ffmpeg: ffmpeg, artwork: useOfficialCover ? track.artworkURL : nil)
            if let warning { job.appendLog("Tagging failed: \(warning)") }
        }
        let note = (match.confident ? "" : "Best guess, please check · ") + "From \(source)"
        finish(job, files: [file], note: note)
    }

    private func finish(_ job: DownloadJob, files: [URL], note: String) {
        job.outputFiles = files
        job.progress = nil
        job.detail = note
        job.state = .finished
        if settings.stemsEnabled, settings.stemsAfterDownload, StemEngine.shared.isReady { enqueueStems(job) }
    }

    // MARK: Stem separation

    private var stemQueue: [DownloadJob] = []
    private var stemWorkerBusy = false

    /// The "Split into stems" button. Offers to install the engine first if it isn't there yet.
    func requestStems(_ job: DownloadJob) {
        guard settings.stemsEnabled, job.canSplitStems else { return }
        let engine = StemEngine.shared
        if engine.isReady {
            enqueueStems(job)
            return
        }
        guard StemEngine.isSupportedMac else {
            presentAlert("Stem separation needs Apple Silicon",
                         "The separation engine (PyTorch) doesn't run on Intel Macs.")
            return
        }
        guard !engine.isInstalling else {
            presentAlert("The stem engine is still installing", "Watch its progress in Settings › General, then try again.")
            return
        }
        let alert = NSAlert()
        alert.messageText = "Install the stem separation engine?"
        alert.informativeText = "AudioGrab downloads Demucs, an open-source AI model that runs on your Mac. It's about 600 MB, is only downloaded once, and lives in Application Support (you can remove it in Settings)."
        alert.addButton(withTitle: "Install and Split")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        job.isSplittingStems = true
        job.stemError = nil
        job.stemProgress = nil
        job.stemStatus = "Installing the stem engine…"
        job.stemTask = Task {
            await engine.installAndWait()
            job.stemTask = nil
            job.isSplittingStems = false
            if engine.isReady {
                self.enqueueStems(job)
            } else if case .failed(let message) = engine.status {
                job.stemError = "Couldn't install the stem engine: \(message)"
            }
            self.revision &+= 1
        }
    }

    private func enqueueStems(_ job: DownloadJob) {
        guard job.canSplitStems, !stemQueue.contains(where: { $0 === job }) else { return }
        guard tools.ffmpeg != nil else {
            job.stemError = "ffmpeg isn't installed — see Settings › Tools."
            return
        }
        job.isSplittingStems = true
        job.stemError = nil
        job.stemProgress = nil
        job.stemStatus = "Waiting…"
        stemQueue.append(job)
        revision &+= 1
        pumpStems()
    }

    /// One song at a time: separation uses every CPU core.
    private func pumpStems() {
        guard settings.stemsEnabled else {
            // Switched off: drop whatever was waiting (a split already running finishes or can be cancelled).
            for job in stemQueue { job.isSplittingStems = false; job.stemStatus = "" }
            stemQueue.removeAll()
            revision &+= 1
            return
        }
        guard !stemWorkerBusy, !stemQueue.isEmpty else { return }
        let job = stemQueue.removeFirst()
        stemWorkerBusy = true
        job.stemTask = Task {
            await self.runStems(job)
            job.stemTask = nil
            job.isSplittingStems = false
            self.stemWorkerBusy = false
            self.revision &+= 1
            self.pumpStems()
        }
    }

    private func cancelStems(_ job: DownloadJob) {
        if let task = job.stemTask {
            task.cancel()
        } else {
            stemQueue.removeAll { $0 === job }
            job.isSplittingStems = false
            job.stemStatus = ""
            revision &+= 1
        }
    }

    private func runStems(_ job: DownloadJob) async {
        guard let ffmpeg = tools.ffmpeg else {
            job.stemError = "ffmpeg isn't installed — see Settings › Tools."
            return
        }
        let files = job.audioFiles
        var options = StemSeparator.Options(
            format: settings.format, mp3Quality: settings.mp3Quality,
            includeInstrumental: settings.stemsInstrumental, moveOriginal: settings.stemsKeepOriginal, ffmpeg: ffmpeg)
        if job.isDroppedFile { options.copyInsteadOfMove = true }
        var folders: [URL] = []
        do {
            for (index, file) in files.enumerated() {
                if job.isDroppedFile {
                    // A song from elsewhere: put the stems beside it, or in the download folder if that
                    // location can't be written to (a read-only disk, for example).
                    let home = file.deletingLastPathComponent()
                    options.outputParent = FileManager.default.isWritableFile(atPath: home.path) ? nil : settings.outputFolder
                    try? FileManager.default.createDirectory(at: settings.outputFolder, withIntermediateDirectories: true)
                }
                let prefix = files.count > 1 ? "Song \(index + 1) of \(files.count) · " : ""
                let share = 1 / Double(files.count)
                let base = Double(index) * share
                let result = try await StemSeparator.separate(
                    file, options: options,
                    onProgress: { fraction, note in
                        await MainActor.run {
                            job.stemProgress = fraction.map { base + $0 * share }
                            job.stemStatus = prefix + note
                        }
                    },
                    onLog: { line in await MainActor.run { job.appendLog(line) } })
                folders.append(result.folder)
                // The original may now live inside the stems folder: keep the row pointing at it.
                if result.original != file, let position = job.outputFiles.firstIndex(of: file) {
                    job.outputFiles[position] = result.original
                }
            }
            job.stemFolders = folders
            job.stemStatus = "Stems saved"
        } catch {
            job.stemFolders = folders
            if error is CancellationError || Task.isCancelled {
                job.stemStatus = ""
            } else {
                job.stemError = error.localizedDescription
                job.appendLog("Stem separation failed: \(error.localizedDescription)")
            }
        }
        job.stemProgress = nil
    }

    private func presentAlert(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    // MARK: yt-dlp

    /// Runs yt-dlp. Browser cookies are optional: when the chosen browser's cookies can't be read
    /// (the browser isn't installed, or its profile is somewhere else), try again without them
    /// instead of failing, because most links work without being signed in.
    private func runYTDLP(_ request: YTDLPRequest, for job: DownloadJob, matching: Bool) async throws -> YTDLPResult {
        var cookies = settings.cookieBrowser
        var result = try await runYTDLPOnce(request, for: job, matching: matching, cookies: cookies)
        if cookies != .none, result.files.isEmpty, let message = result.errorMessage, YTDLP.isCookieProblem(message) {
            job.appendLog("Couldn't read \(cookies.label) cookies, so trying again without them.")
            cookies = .none
            result = try await runYTDLPOnce(request, for: job, matching: matching, cookies: cookies)
        }
        return result
    }

    private func runYTDLPOnce(_ request: YTDLPRequest, for job: DownloadJob, matching: Bool, cookies: CookieBrowser) async throws -> YTDLPResult {
        guard let ytdlp = tools.ytdlp else {
            throw DownloadError.failed("yt-dlp isn't installed — see Settings › Tools.")
        }
        let options = YTDLP.Options(
            format: settings.format,
            mp3Quality: settings.mp3Quality,
            cookies: cookies,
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
        return YTDLPResult(status: status, files: collector.files, errorMessage: collector.lastError, started: collector.started)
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
        case .destination(let path):
            collector.started.append(path.hasPrefix("/") ? URL(fileURLWithPath: path) : directory.appendingPathComponent(path))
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

    func revealStems() {
        let existing = stemFolders.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(existing)
    }

    func openFile() {
        guard let file = outputFiles.first, FileManager.default.fileExists(atPath: file.path) else { return }
        NSWorkspace.shared.open(file)
    }
}
