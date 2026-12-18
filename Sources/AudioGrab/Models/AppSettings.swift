import Foundation

/// User preferences, persisted in UserDefaults.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    static let defaultTemplate = "%(title).150B.%(ext)s"

    private enum Key {
        static let outputFolder = "outputFolder"
        static let format = "format"
        static let mp3Quality = "mp3Quality"
        static let embedThumbnail = "embedThumbnail"
        static let downloadPlaylists = "downloadPlaylists"
        static let collectionSubfolders = "collectionSubfolders"
        static let maxConcurrent = "maxConcurrent"
        static let filenameTemplate = "filenameTemplate"
        static let cookieBrowser = "cookieBrowser"
        static let customYtDlpPath = "customYtDlpPath"
        static let customFfmpegPath = "customFfmpegPath"
        static let autoUpdateYtDlp = "autoUpdateYtDlp"
        static let autoCheckAppUpdates = "autoCheckAppUpdates"
        static let stemsEnabled = "stemsEnabled"
        static let stemsAfterDownload = "stemsAfterDownload"
        static let stemsInstrumental = "stemsInstrumental"
        static let stemsKeepOriginal = "stemsKeepOriginal"
    }

    @Published var outputFolder: URL { didSet { store(outputFolder.path, Key.outputFolder) } }
    @Published var format: AudioFormat { didSet { store(format.rawValue, Key.format) } }
    @Published var mp3Quality: MP3Quality { didSet { store(mp3Quality.rawValue, Key.mp3Quality) } }
    @Published var embedThumbnail: Bool { didSet { store(embedThumbnail, Key.embedThumbnail) } }
    @Published var downloadPlaylists: Bool { didSet { store(downloadPlaylists, Key.downloadPlaylists) } }
    @Published var collectionSubfolders: Bool { didSet { store(collectionSubfolders, Key.collectionSubfolders) } }
    @Published var maxConcurrent: Int { didSet { store(maxConcurrent, Key.maxConcurrent) } }
    @Published var filenameTemplate: String { didSet { store(filenameTemplate, Key.filenameTemplate) } }
    @Published var cookieBrowser: CookieBrowser { didSet { store(cookieBrowser.rawValue, Key.cookieBrowser) } }
    @Published var customYtDlpPath: String { didSet { store(customYtDlpPath, Key.customYtDlpPath) } }
    @Published var customFfmpegPath: String { didSet { store(customFfmpegPath, Key.customFfmpegPath) } }
    @Published var autoUpdateYtDlp: Bool { didSet { store(autoUpdateYtDlp, Key.autoUpdateYtDlp) } }
    @Published var autoCheckAppUpdates: Bool { didSet { store(autoCheckAppUpdates, Key.autoCheckAppUpdates) } }
    @Published var stemsEnabled: Bool { didSet { store(stemsEnabled, Key.stemsEnabled) } }
    @Published var stemsAfterDownload: Bool { didSet { store(stemsAfterDownload, Key.stemsAfterDownload) } }
    @Published var stemsKeepOriginal: Bool { didSet { store(stemsKeepOriginal, Key.stemsKeepOriginal) } }
    @Published var stemsInstrumental: Bool { didSet { store(stemsInstrumental, Key.stemsInstrumental) } }

    private init() {
        let defaults = UserDefaults.standard
        let music = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Music")

        outputFolder = defaults.string(forKey: Key.outputFolder).map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? music.appendingPathComponent("AudioGrab", isDirectory: true)
        format = defaults.string(forKey: Key.format).flatMap(AudioFormat.init(rawValue:)) ?? .mp3
        mp3Quality = defaults.string(forKey: Key.mp3Quality).flatMap(MP3Quality.init(rawValue:)) ?? .k320
        embedThumbnail = defaults.object(forKey: Key.embedThumbnail) as? Bool ?? true
        downloadPlaylists = defaults.object(forKey: Key.downloadPlaylists) as? Bool ?? false
        collectionSubfolders = defaults.object(forKey: Key.collectionSubfolders) as? Bool ?? true
        maxConcurrent = defaults.object(forKey: Key.maxConcurrent) as? Int ?? 2
        filenameTemplate = defaults.string(forKey: Key.filenameTemplate) ?? Self.defaultTemplate
        cookieBrowser = defaults.string(forKey: Key.cookieBrowser).flatMap(CookieBrowser.init(rawValue:)) ?? .none
        customYtDlpPath = defaults.string(forKey: Key.customYtDlpPath) ?? ""
        customFfmpegPath = defaults.string(forKey: Key.customFfmpegPath) ?? ""
        autoUpdateYtDlp = defaults.object(forKey: Key.autoUpdateYtDlp) as? Bool ?? true
        autoCheckAppUpdates = defaults.object(forKey: Key.autoCheckAppUpdates) as? Bool ?? true
        stemsEnabled = defaults.object(forKey: Key.stemsEnabled) as? Bool ?? true
        stemsAfterDownload = defaults.object(forKey: Key.stemsAfterDownload) as? Bool ?? false
        stemsInstrumental = defaults.object(forKey: Key.stemsInstrumental) as? Bool ?? true
        stemsKeepOriginal = defaults.object(forKey: Key.stemsKeepOriginal) as? Bool ?? true
    }

    private func store(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }
}
