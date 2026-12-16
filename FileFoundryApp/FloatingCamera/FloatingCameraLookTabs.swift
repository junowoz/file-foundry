import SwiftUI

private func range(_ r: ClosedRange<CGFloat>) -> ClosedRange<Double> { Double(r.lowerBound)...Double(r.upperBound) }

/// Image tab: what macOS can do to the picture, and the adjustments File Foundry applies.
struct FloatingCameraImageTab: View {
    @Bindable var controller: FloatingCameraController

    var body: some View {
        VStack(alignment: .leading, spacing: RackLayout.l) {
            FloatingCameraCard {
                FloatingCameraRow("Video Effects", isEnabled: controller.isOn) {
                    Button("Video Effects\u{2026}") { controller.showVideoEffects() }
                }
                FloatingCameraNote(text: "Blur or replace your background and adjust lighting.")
                FloatingCameraRow("Center Stage", isEnabled: controller.supportsCenterStage) {
                    Toggle("Center Stage", isOn: Binding(get: { controller.centerStageEnabled }, set: { controller.setCenterStage($0) }))
                        .toggleStyle(.switch).labelsHidden()
                }
            }
            FloatingCameraCard {
                FloatingCameraSliderRow(label: "Brightness", value: $controller.settings.image.brightness.asDouble,
                                        range: range(FloatingCameraImageAdjustments.brightnessRange),
                                        format: { FloatingCameraFormat.signed($0, neutral: 0, span: 0.5) })
                FloatingCameraSliderRow(label: "Contrast", value: $controller.settings.image.contrast.asDouble,
                                        range: range(FloatingCameraImageAdjustments.contrastRange),
                                        format: { FloatingCameraFormat.signed($0, neutral: 1, span: 0.5) })
                FloatingCameraSliderRow(label: "Saturation", value: $controller.settings.image.saturation.asDouble,
                                        range: range(FloatingCameraImageAdjustments.saturationRange),
                                        format: { FloatingCameraFormat.signed($0, neutral: 1, span: 1) })
                FloatingCameraSliderRow(label: "Hue", value: $controller.settings.image.hue.asDouble,
                                        range: range(FloatingCameraImageAdjustments.hueRange),
                                        format: FloatingCameraFormat.degrees)
                FloatingCameraRow("Tint") {
                    ColorPicker("Tint", selection: $controller.settings.image.tint.swiftUIColor, supportsOpacity: false).labelsHidden()
                }
                FloatingCameraSliderRow(label: "Tint Strength", value: $controller.settings.image.tintStrength.asDouble,
                                        range: range(FloatingCameraImageAdjustments.tintStrengthRange),
                                        format: FloatingCameraFormat.percent)
                FloatingCameraRow("") {
                    Button("Reset") { controller.resetImage() }
                        .disabled(controller.settings.image.isNeutral)
                        .accessibilityLabel("Reset image adjustments")
                }
            }
        }
    }
}

/// Text tab: the caption on the bubble.
struct FloatingCameraTextTab: View {
    @Bindable var controller: FloatingCameraController
    @State private var families: [String] = []

    var body: some View {
        FloatingCameraCard {
            FloatingCameraRow("Show Text") {
                Toggle("Show text", isOn: $controller.settings.label.enabled).toggleStyle(.switch).labelsHidden()
            }
            FloatingCameraRow("Text") {
                HStack(spacing: RackLayout.s) {
                    TextField("Text", text: textBinding)
                        .labelsHidden()
                        .accessibilityLabel("Text on the camera")
                    Text("\(controller.settings.label.text.count)/\(FloatingCameraLabel.maxLength)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: FloatingCameraLayout.valueWidth, alignment: .trailing)
                        .accessibilityHidden(true)
                }
            }
            FloatingCameraRow("Font") {
                Picker("Font", selection: $controller.settings.label.fontFamily) {
                    Text("System Rounded").tag(String?.none)
                    ForEach(FloatingCameraFonts.options(installed: families, selected: controller.settings.label.fontFamily), id: \.self) {
                        Text($0).tag(Optional($0))
                    }
                }
                .pickerStyle(.menu).labelsHidden()
            }
            FloatingCameraSliderRow(label: "Size", value: $controller.settings.label.fontSize.asDouble,
                                    range: range(FloatingCameraLabel.sizeRange), format: FloatingCameraFormat.points)
            FloatingCameraRow("Bold") {
                Toggle("Bold", isOn: $controller.settings.label.bold).toggleStyle(.switch).labelsHidden()
            }
            FloatingCameraRow("Text Color") {
                ColorPicker("Text Color", selection: $controller.settings.label.textColor.swiftUIColor, supportsOpacity: false).labelsHidden()
            }
            FloatingCameraRow("Background") {
                ColorPicker("Background", selection: $controller.settings.label.backgroundColor.swiftUIColor, supportsOpacity: true).labelsHidden()
            }
            FloatingCameraRow("Position") {
                Picker("Text position", selection: $controller.settings.label.position) {
                    ForEach(FloatingCameraLabelPosition.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
            }
        }
        .task { if families.isEmpty { families = await FloatingCameraFonts.installedFamilies() } }
    }

    /// The field never holds more than the limit; the counter shows how much is used.
    private var textBinding: Binding<String> {
        Binding(get: { controller.settings.label.text },
                set: { controller.settings.label.text = String($0.prefix(FloatingCameraLabel.maxLength)) })
    }
}
