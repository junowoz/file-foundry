import AppKit
import SwiftUI

/// The content of the main window; shared by the normal window and the one opened from the menu bar.
struct FileFoundryMainContent: View {
    let mediaStore: AppStore

    var body: some View {
        FileFoundryRootView(mediaStore: mediaStore)
            .frame(minWidth: MainWindow.minWidth, minHeight: 520)
    }
}

/// Brings the main window up. "Open File Foundry" in the camera menu goes through here.
@MainActor
enum MainWindow {
    static let sidebarMin: CGFloat = 200
    static let sidebarMax: CGFloat = 260
    /// The widest sidebar plus a rack's own pane and content. Below this the split view squeezes the sidebar
    /// under its minimum and its rows slide out of view on the left.
    static let minWidth = sidebarMax + RackLayout.paneMin + RackLayout.contentMin + RackLayout.xl

    /// Set when the app was started with `--menu-bar`: that launch has no SwiftUI window scene at all.
    static var menuBarHost: MenuBarModeWindow?

    static func open() {
        if let menuBarHost {
            menuBarHost.show()
            return
        }
        NSApp.activate()
        if let window = NSApp.windows.first(where: { !($0 is NSPanel) && $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            // The window was closed: opening the app again asks it to open a new one.
            NSWorkspace.shared.open(Bundle.main.bundleURL)
        }
    }
}

/// Owns the main window of a menu bar launch. The app has no Dock icon until the window is opened,
/// and goes back to having none when the window is closed.
@MainActor
final class MenuBarModeWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var mediaStore: AppStore?

    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    private func makeWindow() -> NSWindow {
        let store = mediaStore ?? AppStore()
        mediaStore = store
        let window = NSWindow(contentViewController: NSHostingController(rootView: FileFoundryMainContent(mediaStore: store)))
        window.title = "File Foundry"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 1000, height: 680))
        window.setFrameAutosaveName("FileFoundryMenuBarWindow")
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        return window
    }
}
