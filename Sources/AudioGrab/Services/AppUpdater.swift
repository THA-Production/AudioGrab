import AppKit
import Foundation

/// Checks GitHub Releases for a newer AudioGrab and, if the user agrees,
/// downloads it, replaces the running app and relaunches.
///
/// A release must have a tag like `v1.2.0` and an attached `AudioGrab.zip`
/// containing `AudioGrab.app` (the GitHub Actions workflow does this).
@MainActor
final class AppUpdater: ObservableObject {
    static let shared = AppUpdater()

    static let repo = "THA-Production/AudioGrab"
    static let assetName = "AudioGrab.zip"

    @Published private(set) var isChecking = false
    @Published private(set) var isInstalling = false
    @Published private(set) var status: String?

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadURL: URL
            enum CodingKeys: String, CodingKey { case name; case browserDownloadURL = "browser_download_url" }
        }
        let tagName: String
        let htmlURL: URL
        let body: String?
        let assets: [Asset]
        enum CodingKeys: String, CodingKey { case tagName = "tag_name"; case htmlURL = "html_url"; case body, assets }
    }

    /// `userInitiated` shows "you're up to date" and errors; the silent launch check doesn't.
    func checkForUpdates(userInitiated: Bool) async {
        guard !isChecking, !isInstalling else { return }
        isChecking = true
        defer { isChecking = false }

        do {
            let release = try await fetchLatest()
            let latest = release.tagName.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            guard Self.isNewer(latest, than: currentVersion) else {
                status = "AudioGrab \(currentVersion) is up to date."
                if userInitiated { alert("You're up to date", "AudioGrab \(currentVersion) is the latest version.") }
                return
            }
            status = "Version \(latest) is available."
            promptToInstall(release, version: latest)
        } catch {
            status = "Couldn't check for updates."
            if userInitiated { alert("Couldn't check for updates", error.localizedDescription) }
        }
    }

    // MARK: - Network

    private func fetchLatest() async throws -> Release {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("AudioGrab/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw UpdateError.message("GitHub didn't return a release (is there a published release yet?).")
        }
        return try JSONDecoder().decode(Release.self, from: data)
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        let y = b.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    // MARK: - UI

    private func promptToInstall(_ release: Release, version: String) {
        let alert = NSAlert()
        alert.messageText = "AudioGrab \(version) is available"
        alert.informativeText = "You have \(currentVersion)."
            + ((release.body?.isEmpty == false) ? "\n\n" + String(release.body!.prefix(600)) : "")
        alert.addButton(withTitle: "Install and Relaunch")
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "Release Notes")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            guard let asset = release.assets.first(where: { $0.name == Self.assetName }) else {
                NSWorkspace.shared.open(release.htmlURL)
                return
            }
            Task { await install(from: asset.browserDownloadURL) }
        case .alertThirdButtonReturn:
            NSWorkspace.shared.open(release.htmlURL)
        default:
            break
        }
    }

    private func alert(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    // MARK: - Install

    private enum UpdateError: LocalizedError {
        case message(String)
        var errorDescription: String? { if case .message(let m) = self { return m }; return nil }
    }

    private func install(from url: URL) async {
        let appURL = Bundle.main.bundleURL
        guard appURL.pathExtension == "app" else {
            alert("Can't update this copy", "Updates only work for the installed AudioGrab.app, not a `swift run` build.")
            return
        }
        isInstalling = true
        status = "Downloading update…"
        do {
            let (zip, _) = try await URLSession.shared.download(from: url)
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("AudioGrabUpdate-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let zipCopy = work.appendingPathComponent("update.zip")
            try FileManager.default.moveItem(at: zip, to: zipCopy)

            let extracted = work.appendingPathComponent("new")
            try run("/usr/bin/ditto", ["-x", "-k", zipCopy.path, extracted.path])
            let newApp = extracted.appendingPathComponent("AudioGrab.app")
            guard FileManager.default.fileExists(atPath: newApp.path) else {
                throw UpdateError.message("The download didn't contain AudioGrab.app.")
            }
            // Fail now (not after quitting) if the new build is broken.
            try run("/usr/bin/codesign", ["--verify", "--deep", newApp.path])

            // A detached helper waits for us to quit, swaps the bundle and relaunches.
            let script = """
            while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.3; done
            rm -rf "$1.old"
            mv "$1" "$1.old" && cp -R "$2" "$1" && rm -rf "$1.old" || { [ -d "$1.old" ] && rm -rf "$1" && mv "$1.old" "$1"; }
            xattr -dr com.apple.quarantine "$1" 2>/dev/null
            open "$1"
            rm -rf "$3"
            """
            let helper = Process()
            helper.executableURL = URL(fileURLWithPath: "/bin/bash")
            helper.arguments = ["-c", script, "bash", appURL.path, newApp.path, work.path]
            try helper.run()

            status = "Installing…"
            NSApp.terminate(nil)
        } catch {
            isInstalling = false
            status = "Update failed."
            alert("Update failed", error.localizedDescription)
        }
    }

    private func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw UpdateError.message("\(URL(fileURLWithPath: tool).lastPathComponent) failed (code \(p.terminationStatus)).")
        }
    }
}
