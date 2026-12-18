import AppKit
import SwiftUI

struct JobRow: View {
    @ObservedObject var job: DownloadJob
    @EnvironmentObject private var manager: DownloadManager
    @EnvironmentObject private var settings: AppSettings
    @State private var showingLog = false

    var body: some View {
        HStack(spacing: 12) {
            PlatformIcon(platform: job.platform, size: 34)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(job.title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let group = job.groupName {
                        Text(group)
                            .font(.caption2)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.primary.opacity(0.08)))
                            .foregroundStyle(.secondary)
                    }
                }

                (Text(job.subtitle).foregroundColor(.secondary)
                    + Text("  ·  ").foregroundColor(.secondary)
                    + Text(statusText).foregroundColor(statusColor))
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(helpText)

                if job.state.isActive {
                    if let progress = job.progress {
                        ProgressView(value: progress)
                            .progressViewStyle(.linear)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                    }
                } else if job.isSplittingStems {
                    if let progress = job.stemProgress {
                        ProgressView(value: progress)
                            .progressViewStyle(.linear)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                    }
                }
            }

            Spacer(minLength: 8)

            actions
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { job.revealInFinder() }
        .contextMenu { menu }
        .sheet(isPresented: $showingLog) { JobLogView(job: job) }
    }

    // MARK: Status

    private var statusText: String {
        if job.isSplittingStems { return job.stemStatus.isEmpty ? "Splitting into stems…" : job.stemStatus }
        if let error = job.stemError { return "Stems failed: " + error }
        if !job.stemFolders.isEmpty, job.state == .finished || job.state == .skipped {
            return "Done · stems saved (vocals, drums, bass, other)"
        }
        switch job.state {
        case .queued: return "Waiting…"
        case .resolving: return "Reading track info…"
        case .searching: return "Finding the best match on YouTube…"
        case .downloading: return job.detail.isEmpty ? "Downloading…" : job.detail
        case .processing(let label): return label
        case .tagging: return "Writing tags and cover art…"
        case .finished, .skipped: return job.detail.isEmpty ? "Done" : job.detail
        case .failed(let message): return message
        case .cancelled: return "Cancelled"
        }
    }

    private var statusColor: Color {
        if job.isSplittingStems { return .secondary }
        if job.stemError != nil { return .red }
        switch job.state {
        case .finished: return .green
        case .skipped: return .secondary
        case .failed: return .red
        case .cancelled: return .orange
        default: return .secondary
        }
    }

    private var helpText: String {
        var lines = [statusText]
        if let matched = job.matchedTitle { lines.append("Matched on YouTube: \(matched)") }
        lines.append(job.sourceURL.absoluteString)
        return lines.joined(separator: "\n")
    }

    // MARK: Actions

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 6) {
            switch job.state {
            case .finished, .skipped:
                if job.isSplittingStems {
                    iconButton("xmark.circle", help: "Cancel stem splitting") { manager.cancel(job) }
                } else {
                    if job.canSplitStems && settings.stemsEnabled {
                        iconButton("waveform.path.badge.plus",
                                   help: job.stemFolders.isEmpty ? "Split into stems (vocals, drums, bass, other)" : "Split into stems again") {
                            manager.requestStems(job)
                        }
                    }
                    if !job.stemFolders.isEmpty {
                        iconButton("folder", help: "Show stems in Finder") { job.revealStems() }
                    }
                    iconButton("play.circle", help: "Open") { job.openFile() }
                    iconButton("magnifyingglass.circle", help: "Show in Finder") { job.revealInFinder() }
                }
            case .failed:
                if job.needsSongName {
                    iconButton("text.magnifyingglass", help: "Search by song name…") { manager.promptSongName(for: job) }
                }
                iconButton("doc.text.magnifyingglass", help: "Show log") { showingLog = true }
                iconButton("arrow.clockwise.circle", help: "Try again") { manager.retry(job) }
            case .cancelled:
                iconButton("arrow.clockwise.circle", help: "Try again") { manager.retry(job) }
            default:
                iconButton("xmark.circle", help: "Cancel") { manager.cancel(job) }
            }
            if job.state.isFinal && !job.isSplittingStems {
                iconButton("trash", help: "Remove from list") { manager.remove(job) }
            }
        }
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15))
        }
        .buttonStyle(.borderless)
        .help(help)
    }

    @ViewBuilder
    private var menu: some View {
        if !job.outputFiles.isEmpty {
            Button("Open") { job.openFile() }
            Button("Show in Finder") { job.revealInFinder() }
            Divider()
        }
        if job.canSplitStems && settings.stemsEnabled {
            Button("Split into Stems") { manager.requestStems(job) }
        }
        if !job.stemFolders.isEmpty {
            Button("Show Stems in Finder") { job.revealStems() }
        }
        if (job.canSplitStems && settings.stemsEnabled) || !job.stemFolders.isEmpty { Divider() }
        Button("Copy Link") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(job.sourceURL.absoluteString, forType: .string)
        }
        if job.needsSongName, case .failed = job.state {
            Button("Search by Song Name…") { manager.promptSongName(for: job) }
        }
        Button("Show Log") { showingLog = true }
        Divider()
        if job.state.canRetry {
            Button("Try Again") { manager.retry(job) }
        }
        if !job.state.isFinal || job.isSplittingStems {
            Button("Cancel") { manager.cancel(job) }
        }
        Button("Remove from List", role: .destructive) { manager.remove(job) }
    }
}

struct JobLogView: View {
    @ObservedObject var job: DownloadJob
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(job.title)
                .font(.headline)
                .lineLimit(1)
            ScrollView {
                Text(job.log.isEmpty ? "No output yet." : job.log.joined(separator: "\n"))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
            HStack {
                Button("Copy Log") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(job.log.joined(separator: "\n"), forType: .string)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 640, height: 420)
    }
}
