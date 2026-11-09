import AppKit
import SwiftUI

@main
struct AudioGrabApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var settings = AppSettings.shared
    @StateObject private var tools = ToolStatus.shared
    @StateObject private var manager = DownloadManager.shared

    var body: some Scene {
        Window("AudioGrab", id: "main") {
            ContentView()
                .environmentObject(settings)
                .environmentObject(tools)
                .environmentObject(manager)
                .frame(minWidth: 620, minHeight: 440)
        }
        .defaultSize(width: 780, height: 580)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    Task { await AppUpdater.shared.checkForUpdates(userInitiated: true) }
                }
            }
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Downloads") {
                Button("Paste Links and Download") {
                    manager.add(text: NSPasteboard.general.string(forType: .string) ?? "")
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])

                Button("Open Download Folder") {
                    try? FileManager.default.createDirectory(at: settings.outputFolder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(settings.outputFolder)
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Divider()

                Button("Clear Finished") { manager.clearFinished() }
                    .keyboardShortcut("k")
                Button("Cancel All") { manager.cancelAll() }
            }
        }

        Settings {
            SettingsView()
                .environmentObject(settings)
                .environmentObject(tools)
                .environmentObject(manager)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched with `swift run` instead of from the .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        if AppSettings.shared.autoCheckAppUpdates {
            Task { await AppUpdater.shared.checkForUpdates(userInitiated: false) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard DownloadManager.shared.hasRunningJobs else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Downloads are still running"
        alert.informativeText = "Quitting AudioGrab will cancel them."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Keep Downloading")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        DownloadManager.shared.cancelAll()
    }
}
