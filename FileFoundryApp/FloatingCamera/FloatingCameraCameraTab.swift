import SwiftUI

/// Camera tab: what the bubble is, where it sits, and how the app behaves around it.
struct FloatingCameraCameraTab: View {
    @Bindable var controller: FloatingCameraController
    let login: FloatingCameraLoginItem

    var body: some View {
        VStack(alignment: .leading, spacing: RackLayout.l) {
            FloatingCameraCard { bubble }
            FloatingCameraCard { behavior }
        }
    }

    private var settings: FloatingCameraSettings { controller.settings }

    @ViewBuilder private var bubble: some View {
        FloatingCameraRow("Camera") {
            Picker("Camera", selection: Binding(get: { controller.selectedCameraID }, set: { controller.setCamera($0) })) {
                Text("Automatic").tag(String?.none)
                ForEach(controller.devices) { Text($0.name).tag(Optional($0.id)) }
            }
            .pickerStyle(.menu).labelsHidden()
        }
        FloatingCameraRow("Shape") {
            Picker("Shape", selection: Binding(get: { settings.shape }, set: { controller.setShape($0) })) {
                ForEach(FloatingCameraShape.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
        }
        FloatingCameraRow("Aspect Ratio", isEnabled: settings.shape.allowsAspect) {
            Picker("Aspect Ratio", selection: Binding(get: { settings.aspect }, set: { controller.setAspect($0) })) {
                ForEach(FloatingCameraAspect.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
        }
        FloatingCameraRow("Orientation", isEnabled: settings.shape.allowsAspect && settings.aspect != .square) {
            Picker("Orientation", selection: $controller.settings.orientation) {
                ForEach(FloatingCameraOrientation.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
        }
        FloatingCameraSliderRow(label: "Corner Radius", value: $controller.settings.cornerRadius.asDouble,
                                range: Double(FloatingCameraSettings.cornerRadiusRange.lowerBound)...Double(FloatingCameraSettings.cornerRadiusRange.upperBound),
                                isEnabled: settings.shape.hasCornerRadius,
                                format: { FloatingCameraFormat.percent($0 * 2) })
        FloatingCameraSliderRow(label: "Size", value: $controller.settings.height.asDouble,
                                range: Double(FloatingCameraGeometry.minHeight)...Double(FloatingCameraGeometry.maxHeight),
                                format: FloatingCameraFormat.points)
        FloatingCameraRow("Preset") {
            Picker("Size preset", selection: Binding<FloatingCameraSize?>(
                get: { FloatingCameraSize.matching(height: settings.height) },
                set: { if let size = $0 { controller.setSize(size) } })) {
                ForEach(FloatingCameraSize.allCases) { Text($0.title).tag(Optional($0)) }
            }
            .pickerStyle(.segmented).labelsHidden()
        }
        FloatingCameraSliderRow(label: "Zoom", value: $controller.settings.zoom.asDouble,
                                range: Double(FloatingCameraSettings.zoomRange.lowerBound)...Double(FloatingCameraSettings.zoomRange.upperBound),
                                format: FloatingCameraFormat.zoom)
        FloatingCameraRow("Position") {
            Picker("Position", selection: Binding(
                get: { FloatingCameraPositionChoice(corner: settings.corner) },
                set: { if let corner = $0.corner { controller.setCorner(corner) } })) {
                ForEach(FloatingCameraPositionChoice.all) { choice in
                    Text(choice.title).tag(choice).disabled(!choice.isSelectable)
                }
            }
            .pickerStyle(.menu).labelsHidden()
        }
        FloatingCameraRow("Mirror Image") {
            Toggle("Mirror Image", isOn: $controller.settings.mirrored).toggleStyle(.switch).labelsHidden()
        }
        FloatingCameraSliderRow(label: "Border", value: $controller.settings.borderWidth.asDouble,
                                range: Double(FloatingCameraSettings.borderWidthRange.lowerBound)...Double(FloatingCameraSettings.borderWidthRange.upperBound),
                                format: FloatingCameraFormat.points)
        FloatingCameraRow("Border Color", isEnabled: settings.borderWidth > 0) {
            ColorPicker("Border Color", selection: $controller.settings.borderColor.swiftUIColor, supportsOpacity: false).labelsHidden()
        }
        FloatingCameraRow("Shadow") {
            Toggle("Shadow", isOn: $controller.settings.shadow).toggleStyle(.switch).labelsHidden()
        }
    }

    @ViewBuilder private var behavior: some View {
        FloatingCameraRow("Fade on Hover") {
            Toggle("Fade on hover", isOn: $controller.settings.hoverFade.enabled).toggleStyle(.switch).labelsHidden()
        }
        FloatingCameraSliderRow(label: "Faded Opacity", value: $controller.settings.hoverFade.opacity.asDouble,
                                range: Double(FloatingCameraHoverFade.opacityRange.lowerBound)...Double(FloatingCameraHoverFade.opacityRange.upperBound),
                                isEnabled: settings.hoverFade.enabled, format: FloatingCameraFormat.percent)
        FloatingCameraNote(text: "Fades after the pointer rests on it, then clicks pass through. Drag it before it fades, or hold \u{2318}.")
        FloatingCameraRow("Menu Bar", isEnabled: !controller.menuBarItemRequired) {
            Toggle("Show in menu bar", isOn: $controller.settings.showInMenuBar).toggleStyle(.switch).labelsHidden()
        }
        FloatingCameraRow("Open at Login") {
            Toggle("Open at login", isOn: Binding(get: { login.isOn }, set: { login.set($0) })).toggleStyle(.switch).labelsHidden()
        }
        if login.needsApproval {
            HStack(spacing: RackLayout.s) {
                Text("Allow File Foundry in Login Items to turn this on.").font(.callout)
                Button("Open Login Items Settings") { login.openLoginItemsSettings() }.controlSize(.small)
            }
            .padding(.leading, FloatingCameraLayout.labelWidth + FloatingCameraLayout.columnGap)
        }
        if let error = login.error {
            Text(error).font(.callout).foregroundStyle(.red).lineLimit(3)
                .padding(.leading, FloatingCameraLayout.labelWidth + FloatingCameraLayout.columnGap)
        }
    }
}
