import Darwin
import Foundation

/// Finds yt-dlp and ffmpeg on disk and builds the environment they run in.
enum ToolLocator {
    /// Where AudioGrab keeps its own copy of yt-dlp.
    static var managedBinDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("AudioGrab/bin", isDirectory: true)
    }

    /// Apps launched from Finder get a minimal PATH, so look in the usual install locations ourselves.
    static var searchDirectories: [String] {
        [
            managedBinDirectory.path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/opt/local/bin",
            NSHomeDirectory() + "/.local/bin",
            "/usr/bin",
        ]
    }

    static func locate(_ name: String, customPath: String) -> URL? {
        let fileManager = FileManager.default
        let custom = (customPath.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        if !custom.isEmpty {
            return fileManager.isExecutableFile(atPath: custom) ? URL(fileURLWithPath: custom) : nil
        }
        for directory in searchDirectories {
            let path = (directory as NSString).appendingPathComponent(name)
            if fileManager.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        return nil
    }

    static func environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let existing = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = (searchDirectories + [existing]).joined(separator: ":")
        env["PYTHONUNBUFFERED"] = "1"
        env["PYTHONIOENCODING"] = "utf-8"
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        return env
    }

    /// Downloads the official standalone yt-dlp build into Application Support.
    static func installYtDlp() async throws -> URL {
        let source = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos")!
        let (downloaded, response) = try await URLSession.shared.download(from: source)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw ToolError.message("GitHub answered with an unexpected response while downloading yt-dlp.")
        }

        let fileManager = FileManager.default
        let directory = managedBinDirectory
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("yt-dlp")
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.moveItem(at: downloaded, to: destination)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
        _ = removexattr(destination.path, "com.apple.quarantine", 0)
        return destination
    }
}

enum ToolError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text):
            return text
        }
    }
}

/// Live status of the external tools, shown in the setup banner and Settings.
@MainActor
final class ToolStatus: ObservableObject {
    static let shared = ToolStatus()

    private static let lastUpdateKey = "lastYtDlpUpdateCheck"

    @Published private(set) var ytdlp: URL?
    @Published private(set) var ffmpeg: URL?
    @Published private(set) var ytdlpVersion: String?
    @Published private(set) var ffmpegVersion: String?
    @Published private(set) var busyMessage: String?
    @Published private(set) var hasChecked = false
    @Published var message: String?

    var isReady: Bool { ytdlp != nil && ffmpeg != nil }

    var isManagedYtDlp: Bool {
        guard let ytdlp else { return false }
        return ytdlp.deletingLastPathComponent().standardizedFileURL.path
            == ToolLocator.managedBinDirectory.standardizedFileURL.path
    }

    private init() {}

    func refresh() async {
        let settings = AppSettings.shared
        ytdlp = ToolLocator.locate("yt-dlp", customPath: settings.customYtDlpPath)
        ffmpeg = ToolLocator.locate("ffmpeg", customPath: settings.customFfmpegPath)
        hasChecked = true
        DownloadManager.shared.schedule()

        ytdlpVersion = nil
        ffmpegVersion = nil
        if let ytdlp {
            ytdlpVersion = await Self.firstLine(of: ytdlp, arguments: ["--version"])
        }
        if let ffmpeg, let line = await Self.firstLine(of: ffmpeg, arguments: ["-version"]) {
            // "ffmpeg version 7.1.1 Copyright (c) ..." -> "7.1.1"
            let words = line.split(separator: " ")
            ffmpegVersion = words.count > 2 ? String(words[2]) : line
        }
    }

    func installYtDlp() async {
        guard busyMessage == nil else { return }
        busyMessage = "Downloading yt-dlp…"
        defer { busyMessage = nil }
        do {
            _ = try await ToolLocator.installYtDlp()
            UserDefaults.standard.set(Date(), forKey: Self.lastUpdateKey)
            message = "yt-dlp was installed to \(ToolLocator.managedBinDirectory.path)."
        } catch {
            message = "Couldn't install yt-dlp: \(error.localizedDescription)"
        }
        await refresh()
    }

    func updateYtDlp(silently: Bool = false) async {
        guard let ytdlp, busyMessage == nil else { return }
        busyMessage = "Updating yt-dlp…"
        defer { busyMessage = nil }
        do {
            let result = try await ProcessRunner.capture(
                executable: ytdlp, arguments: ["--update"], environment: ToolLocator.environment())
            UserDefaults.standard.set(Date(), forKey: Self.lastUpdateKey)
            if !silently {
                let summary = result.output
                    .split(separator: "\n")
                    .suffix(4)
                    .joined(separator: "\n")
                message = summary.isEmpty ? "yt-dlp finished with code \(result.status)." : summary
            }
        } catch {
            if !silently { message = "Update failed: \(error.localizedDescription)" }
        }
        await refresh()
    }

    /// YouTube changes often, so keep AudioGrab's own copy of yt-dlp fresh.
    func autoUpdateIfNeeded() async {
        guard AppSettings.shared.autoUpdateYtDlp, isManagedYtDlp,
              !DownloadManager.shared.hasRunningJobs else { return }
        let last = UserDefaults.standard.object(forKey: Self.lastUpdateKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) > 3 * 24 * 60 * 60 else { return }
        await updateYtDlp(silently: true)
    }

    private static func firstLine(of tool: URL, arguments: [String]) async -> String? {
        guard let result = try? await ProcessRunner.capture(
            executable: tool, arguments: arguments, environment: ToolLocator.environment()),
              result.status == 0 else { return nil }
        return result.output
            .split(separator: "\n")
            .first
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
