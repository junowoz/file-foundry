import AVFoundation
import AppKit
import CoreGraphics
import FileFoundryCore

/// macOS access the recorder needs. Computer audio comes from ScreenCaptureKit, which macOS files under Screen Recording.
@MainActor
enum ScribeRecordingPermissions {
    enum Microphone { case allowed, notAsked, denied }

    /// Access was requested since the app started. A grant made after that only applies once the app reopens,
    /// so asking again now would throw a good answer away.
    private(set) static var askedForComputerAudio = false

    static var computerAudio: Bool { CGPreflightScreenCaptureAccess() }
    static var microphone: Microphone {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .allowed
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    /// Asks for Screen Recording. macOS ties a permission to the app's signature, so an entry left by an older build
    /// looks enabled in System Settings but no longer applies, and switching it off and on doesn't help. Removing
    /// that entry first makes macOS ask again for this version.
    static func requestComputerAudio() async {
        guard !computerAudio, !askedForComputerAudio else { return }
        askedForComputerAudio = true
        await forget("ScreenCapture")
        if !CGRequestScreenCaptureAccess() { openSettings("Privacy_ScreenCapture") }
    }

    static func requestMicrophone() async {
        if microphone == .denied { await forget("Microphone") }
        if !(await AVCaptureDevice.requestAccess(for: .audio)) { openSettings("Privacy_Microphone") }
    }

    /// Screen Recording access only reaches an app when it starts.
    static func reopenApp() {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$2\"", "sh",
                             "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundleURL.path]
        guard (try? process.run()) != nil else { return }
        NSApp.terminate(nil)
    }

    private static func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
    }

    /// Clears only this app's own entry for one service.
    private static func forget(_ service: String) async {
        guard Bundle.main.bundleIdentifier == AppMetadata.bundleIdentifier else { return }
        await Task.detached {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/tccutil")
            process.arguments = ["reset", service, AppMetadata.bundleIdentifier]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            if (try? process.run()) != nil { process.waitUntilExit() }
        }.value
    }
}
