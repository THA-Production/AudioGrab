import AppKit
import SwiftUI

/// Shown at the top of the window until yt-dlp and ffmpeg are both available.
struct SetupBanner: View {
    @EnvironmentObject private var tools: ToolStatus

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "wrench.and.screwdriver.fill")
                .font(.title2)
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 8) {
                Text("One-time setup")
                    .font(.headline)

                if tools.ytdlp == nil {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("**yt-dlp** (the download engine) isn't installed yet.")
                        Button {
                            Task { await tools.installYtDlp() }
                        } label: {
                            Label("Install yt-dlp", systemImage: "arrow.down.circle")
                        }
                        .disabled(tools.busyMessage != nil)
                    }
                }

                if tools.ffmpeg == nil {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("**ffmpeg** (used to convert audio) isn't installed. Install it with [Homebrew](https://brew.sh):")
                        CommandSnippet(command: tools.ytdlp == nil ? "brew install yt-dlp ffmpeg" : "brew install ffmpeg")
                            .frame(maxWidth: 420)
                    }
                }

                HStack(spacing: 10) {
                    Button("Check Again") { Task { await tools.refresh() } }
                    if #available(macOS 14.0, *) {
                        SettingsLink { Text("Set Custom Paths…") }
                    } else {
                        Button("Set Custom Paths…") {
                            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                        }
                    }
                    if let busy = tools.busyMessage {
                        ProgressView().controlSize(.small)
                        Text(busy).foregroundStyle(.secondary)
                    }
                }

                if let message = tools.message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.orange.opacity(0.10)))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35)))
    }
}
