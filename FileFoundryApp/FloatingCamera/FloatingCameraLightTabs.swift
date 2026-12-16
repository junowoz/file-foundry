import SwiftUI

/// Light tab: the screen-edge ring light.
struct FloatingCameraLightTab: View {
    @Bindable var ring: RingLightController

    var body: some View {
        FloatingCameraCard {
            FloatingCameraRow("Ring Light") {
                Button { ring.toggle() } label: {
                    Text(ring.isOn ? "Turn Off" : "Turn On").frame(minWidth: 72)
                }
                .accessibilityLabel(ring.isOn ? "Turn off ring light" : "Turn on ring light")
            }
            FloatingCameraRow("Display") {
                Picker("Display", selection: displayBinding) {
                    Text("Main Display").tag(String?.none)
                    ForEach(ring.displays) { Text($0.name).tag(Optional($0.id)) }
                }
                .pickerStyle(.menu).labelsHidden()
            }
            FloatingCameraSliderRow(label: "Temperature", value: $ring.settings.temperature,
                                    range: RingLightSettings.temperatureRange, format: Self.temperatureName)
            FloatingCameraSliderRow(label: "Brightness", value: $ring.settings.brightness,
                                    range: RingLightSettings.brightnessRange, format: FloatingCameraFormat.percent)
            FloatingCameraSliderRow(label: "Width", value: $ring.settings.width,
                                    range: RingLightSettings.widthRange, format: FloatingCameraFormat.percent)
            FloatingCameraSliderRow(label: "Softness", value: $ring.settings.glow,
                                    range: RingLightSettings.glowRange, format: FloatingCameraFormat.percent)
        }
        .onAppear { ring.reloadDisplays() }
    }

    /// A display that is no longer connected counts as the main one, which is what the light does too.
    private var displayBinding: Binding<String?> {
        Binding(get: { ring.displays.contains { $0.id == ring.settings.displayID } ? ring.settings.displayID : nil },
                set: { ring.settings.displayID = $0 })
    }

    static func temperatureName(_ value: Double) -> String { value < 0.4 ? "Warm" : (value > 0.6 ? "Cool" : "Neutral") }
}

/// Shortcuts tab: one recorder per action.
struct FloatingCameraShortcutsTab: View {
    let shortcuts: FloatingCameraShortcuts

    var body: some View {
        FloatingCameraCard {
            ForEach(FloatingCameraShortcutAction.allCases) { action in
                FloatingCameraRow(action.title) {
                    ShortcutRecorder(title: action.title, shortcut: shortcuts.shortcut(for: action),
                                     nameOf: { FloatingCameraShortcutAction(rawValue: $0)?.title ?? $0 },
                                     onChange: { shortcuts.assign($0, to: action) })
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let problem = shortcuts.problems[action] {
                    InlineMessage(text: problem)
                        .padding(.leading, FloatingCameraLayout.labelWidth + FloatingCameraLayout.columnGap)
                }
            }
            FloatingCameraRow("") {
                Button("Restore Defaults") { shortcuts.restoreDefaults() }
                    .disabled(shortcuts.isDefault && shortcuts.problems.isEmpty)
            }
        }
    }
}
