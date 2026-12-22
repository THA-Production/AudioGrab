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

/// The logo of a service, drawn in its brand colours on a rounded tile. The artwork is white-on-
/// transparent PNGs (from Simple Icons, CC0) that get tinted here. Trademarks belong to their owners;
/// they are only used to show which service a link comes from.
@MainActor
private enum PlatformLogo {
    private static var cache: [String: NSImage] = [:]

    static func image(_ name: String) -> NSImage? {
        if let cached = cache[name] { return cached }
        guard let url = Bundle.main.url(forResource: "logo-\(name)", withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        cache[name] = image
        return image
    }
}

struct PlatformIcon: View {
    let platform: Platform
    var size: CGFloat = 32

    private var corner: CGFloat { size * 0.28 }

    var body: some View {
        content
            .frame(width: size, height: size)
            .accessibilityLabel(platform.displayName)
    }

    @ViewBuilder
    private var content: some View {
        switch platform {
        case .instagram where PlatformLogo.image("instagram") != nil:
            tile(LinearGradient(
                colors: [Color(hex: 0xFEDA75), Color(hex: 0xFA7E1E), Color(hex: 0xD62976), Color(hex: 0x962FBF), Color(hex: 0x4F5BD5)],
                startPoint: .bottomLeading, endPoint: .topTrailing)) {
                glyph("instagram", scale: 0.6).foregroundStyle(.white)
            }
        case .tiktok where PlatformLogo.image("tiktok") != nil:
            // TikTok's logo: the note with a cyan and a red copy offset behind it.
            tile(Color.black) {
                ZStack {
                    glyph("tiktok", scale: 0.52).foregroundStyle(Color(hex: 0x25F4EE)).offset(x: -size * 0.035, y: -size * 0.025)
                    glyph("tiktok", scale: 0.52).foregroundStyle(Color(hex: 0xFE2C55)).offset(x: size * 0.035, y: size * 0.025)
                    glyph("tiktok", scale: 0.52).foregroundStyle(.white)
                }
            }
        case .youtube where PlatformLogo.image("youtube") != nil:
            tile(Color.white, border: true) {
                glyph("youtube", scale: 0.72).foregroundStyle(Color(hex: 0xFF0000))
            }
        case .spotify where PlatformLogo.image("spotify") != nil:
            tile(Color.black) {
                glyph("spotify", scale: 0.68).foregroundStyle(Color(hex: 0x1DB954))
            }
        case .appleMusic where PlatformLogo.image("applemusic") != nil:
            // The icon is a rounded square with the note cut out: gradient over white shows a white note.
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.36, style: .continuous).fill(Color.white) // full size, corners tucked inside the icon's own
                glyph("applemusic", scale: 1).foregroundStyle(
                    LinearGradient(colors: [Color(hex: 0xFB5C74), Color(hex: 0xFA233B)], startPoint: .top, endPoint: .bottom))
            }
        case .soundcloud where PlatformLogo.image("soundcloud") != nil:
            tile(Color(hex: 0xFF5500)) {
                glyph("soundcloud", scale: 0.66).foregroundStyle(.white)
            }
        default:
            // Anything else (and a build without the logo files): a symbol on a gradient.
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(LinearGradient(colors: platform.gradient, startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    Image(systemName: platform.symbol)
                        .font(.system(size: size * 0.46, weight: .semibold))
                        .foregroundStyle(.white)
                }
        }
    }

    private func tile<Fill: ShapeStyle, Inner: View>(_ fill: Fill, border: Bool = false, @ViewBuilder inner: () -> Inner) -> some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(fill)
            .overlay { inner() }
            .overlay {
                if border {
                    RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                }
            }
    }

    private func glyph(_ name: String, scale: CGFloat) -> some View {
        Group {
            if let image = PlatformLogo.image(name) {
                Image(nsImage: image)
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            }
        }
        .frame(width: size * scale, height: size * scale)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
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
