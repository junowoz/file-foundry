import SwiftUI

enum FloatingCameraTab: String, CaseIterable, Identifiable {
    case camera, image, text, light, shortcuts
    var id: String { rawValue }
    var title: String {
        switch self {
        case .camera: "Camera"
        case .image: "Image"
        case .text: "Text"
        case .light: "Light"
        case .shortcuts: "Shortcuts"
        }
    }
}

/// The Floating Camera rack: turn the bubble on, then choose how it looks in one of five tabs.
struct FloatingCameraRootView: View {
    @State private var controller = FloatingCameraController.shared
    @State private var ring = RingLightController.shared
    @State private var shortcuts = FloatingCameraShortcuts.shared
    @State private var login = FloatingCameraLoginItem.shared
    @SceneStorage("floatingCamera.tab") private var storedTab = FloatingCameraTab.camera.rawValue

    private var tab: Binding<FloatingCameraTab> {
        Binding(get: { FloatingCameraTab(rawValue: storedTab) ?? .camera }, set: { storedTab = $0.rawValue })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: RackLayout.xl) {
                FloatingCameraStatusCard(controller: controller)
                if controller.state == .permissionDenied {
                    FloatingCameraPermissionCard(controller: controller)
                }
                Picker("Settings", selection: tab) {
                    ForEach(FloatingCameraTab.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                switch tab.wrappedValue {
                case .camera: FloatingCameraCameraTab(controller: controller, login: login)
                case .image: FloatingCameraImageTab(controller: controller)
                case .text: FloatingCameraTextTab(controller: controller)
                case .light: FloatingCameraLightTab(ring: ring)
                case .shortcuts: FloatingCameraShortcutsTab(shortcuts: shortcuts)
                }
            }
            .padding(RackLayout.xl)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) { FloatingCameraStatusBar(controller: controller) }
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("Floating Camera")
    }
}

private struct FloatingCameraStatusCard: View {
    let controller: FloatingCameraController

    var body: some View {
        FloatingCameraCard {
            HStack(spacing: 14) {
                Image(systemName: controller.isOn ? "web.camera.fill" : "web.camera")
                    .font(.system(size: 28, weight: .regular))
                    .foregroundStyle(controller.isOn ? Color.accentColor : .secondary)
                    .symbolRenderingMode(.hierarchical)
                    .frame(width: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.title3.weight(.semibold))
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Button { controller.toggle() } label: {
                    Text(controller.isOn ? "Hide Camera" : "Show Camera").frame(minWidth: 96)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(controller.isOn ? .red : .accentColor)
            }
        }
    }

    private var title: String {
        switch controller.state {
        case .off, .permissionDenied: "Camera is off"
        case .starting: "Starting the camera"
        case .on: "Camera is on"
        case .failed: "Could not start"
        }
    }

    private var subtitle: String {
        switch controller.state {
        case .off: "Show your camera in a floating bubble while you record."
        case .starting: "Waiting for the camera\u{2026}"
        case .on: "Drag it, pull a corner to resize, or double-click to change the size."
        case .failed(let message): message
        case .permissionDenied: "File Foundry needs camera access."
        }
    }
}

private struct FloatingCameraPermissionCard: View {
    let controller: FloatingCameraController

    var body: some View {
        FloatingCameraCard {
            InlineMessage(text: "Camera access is off for File Foundry. Turn it on in System Settings, then show the camera again.")
            Button("Open Camera Settings") { controller.openCameraSettings() }
        }
    }
}

private struct FloatingCameraStatusBar: View {
    let controller: FloatingCameraController

    var body: some View {
        RackStatusBar(status: controller.statusText) {
            Circle().fill(tint).frame(width: 8, height: 8).accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }

    private var tint: Color {
        switch controller.state {
        case .on: .green
        case .failed, .permissionDenied: .orange
        case .starting: .accentColor
        case .off: Color.secondary.opacity(0.5)
        }
    }
}
