import AppKit
import SwiftUI

/// The THA logo (white artwork on transparent), tinted to match the surrounding text.
/// Loaded from the app bundle's Resources; shows nothing when run via `swift run`.
struct THALogo: View {
    var height: CGFloat = 16

    private static let image: NSImage? = {
        guard let url = Bundle.main.url(forResource: "THA-Logo", withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        return image
    }()

    var body: some View {
        if let image = Self.image {
            Image(nsImage: image)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(height: height)
                .foregroundStyle(.secondary)
                .accessibilityLabel("THA")
        }
    }
}

struct PlatformIcon: View {
    let platform: Platform
    var size: CGFloat = 32

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(LinearGradient(colors: platform.gradient, startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: platform.symbol)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .accessibilityLabel(platform.displayName)
    }
}

/// A shell command with a copy button.
struct CommandSnippet: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            Text(command)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
            Spacer(minLength: 0)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
            } label: {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
    }
}

enum FolderPicker {
    @MainActor
    static func choose(startingAt url: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = url
        panel.prompt = "Choose"
        panel.message = "Choose where AudioGrab saves your audio files."
        return panel.runModal() == .OK ? panel.url : nil
    }
}

extension URL {
    /// "/Users/me/Music/AudioGrab" -> "~/Music/AudioGrab"
    var abbreviatedPath: String { (path as NSString).abbreviatingWithTildeInPath }
}
