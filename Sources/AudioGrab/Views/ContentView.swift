import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var tools: ToolStatus
    @EnvironmentObject private var manager: DownloadManager

    @State private var input = ""
    @State private var notice: String?
    @State private var isDropTargeted = false
    @FocusState private var inputFocused: Bool

    private var detectedPlatform: Platform {
        LinkParser.urls(in: input).first.map(Platform.detect) ?? .other
    }

    var body: some View {
        VStack(spacing: 0) {
            if tools.hasChecked && !tools.isReady {
                SetupBanner()
                    .padding([.horizontal, .top], 16)
            }
            inputSection
                .padding(16)
            Divider()
            if manager.jobs.isEmpty {
                EmptyStateView()
            } else {
                List {
                    ForEach(manager.jobs) { job in
                        JobRow(job: job)
                    }
                }
                .listStyle(.inset)
            }
            Divider()
            footer
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.08)))
                    .overlay {
                        Label("Drop links to download, or songs to split into stems", systemImage: "arrow.down.circle.fill")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.url, .plainText], isTargeted: $isDropTargeted, perform: handleDrop)
        .task {
            await tools.refresh()
            await tools.autoUpdateIfNeeded()
        }
    }

    // MARK: Input

    private var inputSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                PlatformIcon(platform: detectedPlatform, size: 28)
                    .animation(.easeInOut(duration: 0.15), value: detectedPlatform)

                TextField("Paste a YouTube, TikTok, Instagram, Spotify or Apple Music link, or type a song name…",
                          text: $input, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .lineLimit(1...4)
                    .focused($inputFocused)
                    .onSubmit(submit)

                if !input.isEmpty {
                    Button {
                        input = ""
                        notice = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tertiary)
                    .help("Clear")
                }

                Button("Paste", action: pasteAndSubmit)
                    .help("Download the links on the clipboard (⇧⌘V)")

                Button(action: submit) {
                    Label("Download", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor)))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(inputFocused ? Color.accentColor.opacity(0.8) : Color.primary.opacity(0.12),
                                  lineWidth: inputFocused ? 2 : 1))

            HStack(spacing: 14) {
                Picker("Format", selection: $settings.format) {
                    ForEach(AudioFormat.allCases) { Text($0.label).tag($0) }
                }
                .fixedSize()

                if settings.format == .mp3 {
                    Picker("Quality", selection: $settings.mp3Quality) {
                        ForEach(MP3Quality.allCases) { Text($0.label).tag($0) }
                    }
                    .fixedSize()
                }

                Spacer()

                Button {
                    if let folder = FolderPicker.choose(startingAt: settings.outputFolder) {
                        settings.outputFolder = folder
                    }
                } label: {
                    Label(settings.outputFolder.abbreviatedPath, systemImage: "folder")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .help("Change where files are saved")

                Button {
                    try? FileManager.default.createDirectory(at: settings.outputFolder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(settings.outputFolder)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                }
                .help("Open the download folder in Finder")
            }
            .controlSize(.small)

            if let notice {
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            THALogo(height: 22)
            Text(manager.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
            if !tools.isReady && !manager.jobs.isEmpty {
                Text("· waiting for setup")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Spacer()
            Toggle("Stems", isOn: $settings.stemsEnabled)
                .toggleStyle(.switch)
                .help(settings.stemsEnabled
                      ? "Stem separation is on: finished downloads can be split into vocals, drums, bass and other. Click to turn it off."
                      : "Stem separation is off. Click to turn it on.")
            if manager.hasRunningJobs {
                Button("Cancel All") { manager.cancelAll() }
            }
            Button("Clear Finished") { manager.clearFinished() }
                .disabled(!manager.hasFinishedJobs)
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: Actions

    private func submit() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if manager.add(text: text) > 0 {
            input = ""
            notice = nil
        } else {
            // Not a link: treat it as a song name and look it up.
            manager.addSearch(text)
            input = ""
            notice = nil
        }
    }

    private func pasteAndSubmit() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            notice = "The clipboard is empty."
            return
        }
        notice = manager.add(text: text) > 0 ? nil : "No links found on the clipboard."
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let manager = self.manager
        let files = DroppedFiles()
        let group = DispatchGroup()
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                accepted = true
                group.enter()
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    defer { group.leave() }
                    guard let url else { return }
                    if url.isFileURL {
                        files.add(url)               // a song from Finder: split it into stems
                    } else {
                        Task { @MainActor in manager.add(text: url.absoluteString) }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                accepted = true
                _ = provider.loadObject(ofClass: String.self) { text, _ in
                    guard let text else { return }
                    Task { @MainActor in manager.add(text: text) }
                }
            }
        }
        // Wait until every dropped item has been read, so several songs are handled together.
        group.notify(queue: .main) {
            let urls = files.urls
            if !urls.isEmpty { manager.addDroppedAudio(urls) }
        }
        return accepted
    }
}

struct EmptyStateView: View {
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 60))
                .foregroundStyle(
                    LinearGradient(colors: [Color(red: 0.98, green: 0.33, blue: 0.47), Color(red: 0.46, green: 0.31, blue: 0.96)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))

            VStack(spacing: 6) {
                Text("Paste or drop a link to grab its audio")
                    .font(.title3.weight(.semibold))
                Text("Single tracks, playlists and albums all work.")
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 16) {
                ForEach(Platform.featured) { platform in
                    VStack(spacing: 6) {
                        PlatformIcon(platform: platform, size: 38)
                        Text(platform.displayName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Text("Spotify and Apple Music are DRM-protected, so AudioGrab reads the song details from the link and downloads the matching audio from YouTube.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Collects the files from a drop, which arrive on background threads.
private final class DroppedFiles: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URL] = []
    func add(_ url: URL) { lock.lock(); stored.append(url); lock.unlock() }
    var urls: [URL] { lock.lock(); defer { lock.unlock() }; return stored }
}
