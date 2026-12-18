import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            AccountSettings()
                .tabItem { Label("Accounts", systemImage: "person.crop.circle") }
            ToolSettings()
                .tabItem { Label("Tools", systemImage: "hammer") }
        }
        .frame(width: 560, height: 480)
    }
}

private struct GeneralSettings: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var manager: DownloadManager
    @StateObject private var updater = AppUpdater.shared

    var body: some View {
        Form {
            Section("Output") {
                LabeledContent("Save to") {
                    HStack {
                        Text(settings.outputFolder.abbreviatedPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("Choose…") {
                            if let folder = FolderPicker.choose(startingAt: settings.outputFolder) {
                                settings.outputFolder = folder
                            }
                        }
                    }
                }
                Picker("Format", selection: $settings.format) {
                    ForEach(AudioFormat.allCases) { Text($0.label).tag($0) }
                }
                if settings.format == .mp3 {
                    Picker("MP3 quality", selection: $settings.mp3Quality) {
                        ForEach(MP3Quality.allCases) { Text($0.label).tag($0) }
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    TextField("File name", text: $settings.filenameTemplate, prompt: Text(AppSettings.defaultTemplate))
                    // Verbatim, so SwiftUI doesn't treat the % signs as format specifiers.
                    Text(verbatim: "A yt-dlp output template, e.g. %(uploader)s - %(title)s.%(ext)s. Spotify and Apple Music tracks are always named “Artist - Title”.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Downloads") {
                Toggle("Embed cover art", isOn: $settings.embedThumbnail)
                Toggle("Download entire playlists from YouTube, SoundCloud, …", isOn: $settings.downloadPlaylists)
                Toggle("Save Spotify / Apple Music albums and playlists in their own folder", isOn: $settings.collectionSubfolders)
                Stepper("Simultaneous downloads: \(settings.maxConcurrent)", value: $settings.maxConcurrent, in: 1...6)
                    .onChange(of: settings.maxConcurrent) { _ in manager.schedule() }
            }

            StemSettingsSection()

            Section("App updates") {
                Toggle("Check for AudioGrab updates automatically", isOn: $settings.autoCheckAppUpdates)
                HStack {
                    Text("Version \(updater.currentVersion)")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Check Now") { Task { await updater.checkForUpdates(userInitiated: true) } }
                        .disabled(updater.isChecking || updater.isInstalling)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct StemSettingsSection: View {
    @EnvironmentObject private var settings: AppSettings
    @StateObject private var engine = StemEngine.shared

    var body: some View {
        Section {
            Toggle("Enable stem separation", isOn: $settings.stemsEnabled)

            if settings.stemsEnabled {
                LabeledContent("Engine") { engineStatus }

                Toggle("Split every download into stems automatically", isOn: $settings.stemsAfterDownload)
                    .disabled(!engine.isReady)
                Toggle("Also save an instrumental (everything except vocals)", isOn: $settings.stemsInstrumental)
                    .disabled(!engine.isReady)
                Toggle("Put the original song inside the stems folder", isOn: $settings.stemsKeepOriginal)
                    .disabled(!engine.isReady)
            }
        } header: {
            Text("Stem separation")
        } footer: {
            Text(settings.stemsEnabled
                 ? "Splits a song into Vocals, Drums, Bass and Other with Demucs, an open-source AI model that runs on your Mac. Use the stems button on a finished download, or turn on automatic splitting. A 4-minute song takes roughly a minute or two on Apple Silicon. Stems are saved in a “(Stems)” folder next to the song, in the format chosen above, and the original song moves into that folder too."
                 : "Stem separation is off: the stems button is hidden and nothing is split. An installed engine stays on your Mac, so turning this back on is instant.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var engineStatus: some View {
        switch engine.status {
        case .unsupported:
            Label("Needs a Mac with Apple Silicon", systemImage: "xmark.circle.fill")
                .foregroundStyle(.secondary)
        case .notInstalled:
            HStack {
                Text("Not installed").foregroundStyle(.secondary)
                Button("Install (about 600 MB)") { engine.install() }
            }
        case .installing(let step, let detail):
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(step)
                    Button("Cancel") { engine.cancelInstall() }
                }
                if !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        case .ready:
            HStack {
                Label(engine.diskUsage.map { "Installed · \($0)" } ?? "Installed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Button("Remove") { engine.remove() }
            }
        case .failed(let message):
            VStack(alignment: .trailing, spacing: 4) {
                Label("Install failed", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .textSelection(.enabled)
                Button("Try Again") { engine.install() }
            }
        }
    }
}

private struct AccountSettings: View {
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        Form {
            Section {
                Picker("Use cookies from", selection: $settings.cookieBrowser) {
                    ForEach(CookieBrowser.allCases) { Text($0.label).tag($0) }
                }
            } header: {
                Text("Browser cookies")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Some Instagram and TikTok posts, age-restricted YouTube videos and “confirm you're not a bot” checks only work when you're signed in. AudioGrab can hand your browser's cookies to yt-dlp — they never leave your Mac.")
                    Text("Safari: give AudioGrab Full Disk Access in System Settings › Privacy & Security. Chrome-based browsers will ask for Keychain access the first time.")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct ToolSettings: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var tools: ToolStatus

    var body: some View {
        Form {
            Section("yt-dlp — download engine") {
                LabeledContent("Status") {
                    status(path: tools.ytdlp, version: tools.ytdlpVersion)
                }
                TextField("Custom path", text: $settings.customYtDlpPath, prompt: Text("Detect automatically"))
                    .onSubmit { Task { await tools.refresh() } }
                HStack {
                    Button(tools.isManagedYtDlp ? "Reinstall" : "Install Built-in Copy") {
                        Task { await tools.installYtDlp() }
                    }
                    Button("Update Now") {
                        Task { await tools.updateYtDlp() }
                    }
                    .disabled(tools.ytdlp == nil)
                    if let busy = tools.busyMessage {
                        ProgressView().controlSize(.small)
                        Text(busy).foregroundStyle(.secondary)
                    }
                }
                .disabled(tools.busyMessage != nil)
                Toggle("Keep the built-in copy up to date automatically", isOn: $settings.autoUpdateYtDlp)
                Text("Installed with Homebrew instead? Update it with `brew upgrade yt-dlp`.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("ffmpeg — audio conversion") {
                LabeledContent("Status") {
                    status(path: tools.ffmpeg, version: tools.ffmpegVersion)
                }
                TextField("Custom path", text: $settings.customFfmpegPath, prompt: Text("Detect automatically"))
                    .onSubmit { Task { await tools.refresh() } }
                CommandSnippet(command: "brew install ffmpeg")
            }

            Section {
                Button("Check Tools Again") { Task { await tools.refresh() } }
                if let message = tools.message {
                    Text(message)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func status(path: URL?, version: String?) -> some View {
        if let path {
            VStack(alignment: .trailing, spacing: 2) {
                Label(version.map { "Version \($0)" } ?? "Found", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text(path.abbreviatedPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        } else {
            Label("Not found", systemImage: "xmark.circle.fill")
                .foregroundStyle(.red)
        }
    }
}
