import AppKit
import Darwin
import FileFoundryCore
import SwiftUI

/// Picks the scene set before SwiftUI starts. A menu bar launch (`--menu-bar`, written by "Open at login") has no
/// window scene at all, so no window can flash up or be restored; `defaultLaunchBehavior(.suppressed)` needs macOS 15.
@main
enum FileFoundryLauncher {
    @MainActor static func main() {
        if LoginItemAgent.isMenuBarLaunch(CommandLine.arguments) {
            FileFoundryMenuBarApp.main()
        } else {
            FileFoundryApp.main()
        }
    }
}

struct FileFoundryMenuBarApp: App {
    @NSApplicationDelegateAdaptor(FileFoundryAppDelegate.self) private var appDelegate
    @State private var mediaStore = AppStore()

    var body: some Scene {
        // Never inserted: the app draws its own item. With Settings as the only scene, macOS opens it at launch.
        MenuBarExtra("File Foundry", systemImage: "web.camera", isInserted: .constant(false)) { EmptyView() }
        Settings { SettingsView(mediaStore: mediaStore) }
    }
}

struct FileFoundryApp: App {
    @NSApplicationDelegateAdaptor(FileFoundryAppDelegate.self) private var appDelegate
    @State private var mediaStore = AppStore()
    init() {
        // Daily background run: no window, runs the cleanup, prints the result and exits.
        if DevServersCommand.handles(CommandLine.arguments) {
            exit(DevServersCommand.runBlocking(arguments: CommandLine.arguments))
        }
        if ProcessInfo.processInfo.environment["FILE_FOUNDRY_VERIFY_FFMPEG"] == "1" {
            let available = ConverterExecutable.probe()
            let path = ConverterExecutable.locate()?.path ?? "none"
            let message = available ? "FFmpeg probe passed: \(path)\n" : "FFmpeg probe failed: \(path)\n"
            FileHandle.standardOutput.write(Data(message.utf8))
            exit(available ? EXIT_SUCCESS : EXIT_FAILURE)
        }
        try? AppUpdateService().cleanupTemporaryFiles()
    }

    var body: some Scene {
        WindowGroup {
            FileFoundryMainContent(mediaStore: mediaStore)
        }

        Settings {
            SettingsView(mediaStore: mediaStore)
        }
        .commands {
            TranscribeCommands()
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    NotificationCenter.default.post(name: .fileFoundryShowUpdater, object: nil)
                }
            }
            CommandGroup(replacing: .help) {
                Button("File Foundry Help") {
                    NSWorkspace.shared.open(AppMetadata.repositoryURL)
                }
            }
        }
    }
}

/// Starts the camera's menu bar item and shortcuts once the GUI is up, and stops the camera and the ring light on quit.
/// It never runs for the `--close-forgotten-servers` path, which exits before the app launches, or under tests.
@MainActor
final class FileFoundryAppDelegate: NSObject, NSApplicationDelegate {
    private let menuBarLaunch = LoginItemAgent.isMenuBarLaunch(CommandLine.arguments)

    func applicationWillFinishLaunching(_ notification: Notification) { prepareMenuBarMode() }

    /// No Dock icon and no window until "Open File Foundry" asks for one.
    private func prepareMenuBarMode() {
        guard menuBarLaunch, MainWindow.menuBarHost == nil, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        NSApp.setActivationPolicy(.accessory)
        MainWindow.menuBarHost = MenuBarModeWindow()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        prepareMenuBarMode()
        FloatingCameraController.shared.installMenuBarItem(required: menuBarLaunch)
        FloatingCameraShortcuts.shared.registerAll()
        // A recording left unfinished by a crash is rebuilt at launch, without waiting for Transcribe to be opened.
        if !ScribeRecordingFinalizer.unfinished(in: TranscribeStore.shared.meetingsRoot).isEmpty {
            Task { await TranscribeStore.shared.bootstrap() }
        }
        Task { await FloatingCameraLoginItem.shared.reconcileAtLaunch() }
    }

    /// Never drops a meeting: a recording is saved before the app quits. Running conversions ask first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let store = TranscribeStore.shared
        if store.recordingPhase != .idle {
            guard store.recordingPhase == .saving || confirmQuit("A meeting is being recorded.", "File Foundry saves the recording before it quits and transcribes it the next time it opens.", quit: "Save and Quit") else { return .terminateCancel }
            Task {
                await store.saveRecordingBeforeQuit()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        if MediaModel.shared.queue.isBusy,
           !confirmQuit("Files are still being converted.", "Quitting stops the conversion. The original files are not changed.", quit: "Quit Anyway") { return .terminateCancel }
        if DownloaderModel.shared.isBusy,
           !confirmQuit("A download is still running.", "Quitting stops it.", quit: "Quit Anyway") { return .terminateCancel }
        return .terminateNow
    }

    private func confirmQuit(_ title: String, _ detail: String, quit: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: quit)
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    func applicationWillTerminate(_ notification: Notification) {
        ProcessRunner.terminateAll()
        RingLightController.shared.hide()
        FloatingCameraController.shared.shutdown()
    }
}
