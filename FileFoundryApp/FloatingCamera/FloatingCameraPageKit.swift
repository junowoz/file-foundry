import AppKit
import CoreText
import SwiftUI

// Building blocks of the Floating Camera page: one label column and one control column with the same widths in every tab.

enum FloatingCameraLayout {
    static let labelWidth: CGFloat = 120
    static let controlWidth: CGFloat = 300
    static let valueWidth: CGFloat = 52
    static let rowHeight: CGFloat = 28
    static let columnGap: CGFloat = RackLayout.l
}

struct FloatingCameraCard<Content: View>: View {
    @ViewBuilder var content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: RackLayout.s) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(RackLayout.l)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: RackLayout.cornerRadius, style: .continuous))
    }
}

/// A label, then its control. A row that does not apply is disabled, never removed, so the page does not jump.
struct FloatingCameraRow<Control: View>: View {
    let label: String
    var isEnabled = true
    @ViewBuilder var control: Control

    init(_ label: String, isEnabled: Bool = true, @ViewBuilder control: () -> Control) {
        self.label = label
        self.isEnabled = isEnabled
        self.control = control()
    }

    var body: some View {
        HStack(alignment: .center, spacing: FloatingCameraLayout.columnGap) {
            Text(label)
                .lineLimit(1)
                .frame(width: FloatingCameraLayout.labelWidth, alignment: .leading)
                .accessibilityHidden(true)
            control
                .frame(width: FloatingCameraLayout.controlWidth, alignment: .leading)
            Spacer(minLength: 0)
        }
        .frame(minHeight: FloatingCameraLayout.rowHeight)
        .disabled(!isEnabled)
    }
}

/// A slider with its value at the end, monospaced so the digits do not shift.
struct FloatingCameraSliderRow: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var isEnabled = true
    let format: (Double) -> String

    var body: some View {
        FloatingCameraRow(label, isEnabled: isEnabled) {
            HStack(spacing: RackLayout.s) {
                Slider(value: $value, in: range)
                    .accessibilityLabel(label)
                    .accessibilityValue(format(value))
                Text(format(value))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: FloatingCameraLayout.valueWidth, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// A short explanation under a row, in the control column.
struct FloatingCameraNote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, FloatingCameraLayout.labelWidth + FloatingCameraLayout.columnGap)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension Binding where Value == CGFloat {
    var asDouble: Binding<Double> {
        Binding<Double>(get: { Double(wrappedValue) }, set: { wrappedValue = CGFloat($0) })
    }
}

// MARK: - Values

enum FloatingCameraFormat {
    static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

    /// "+20", "0" or "-20" for a value `neutral` away from nothing, spread over -100...100.
    static func signed(_ value: Double, neutral: Double, span: Double) -> String {
        let scaled = Int(((value - neutral) / span * 100).rounded())
        return scaled > 0 ? "+\(scaled)" : "\(scaled)"
    }

    static func points(_ value: Double) -> String { "\(Int(value.rounded())) pt" }
    static func zoom(_ value: Double) -> String { String(format: "%.1fx", value) }
    static func degrees(_ value: Double) -> String { "\(Int(value.rounded()))\u{00B0}" }
}

// MARK: - Colors

extension FloatingCameraColor {
    /// A SwiftUI color as sRGB components, each kept inside 0...1.
    init(_ color: Color) {
        let native = NSColor(color)
        let srgb = native.usingColorSpace(.sRGB) ?? native.usingColorSpace(.deviceRGB)
        func part(_ value: CGFloat?, _ fallback: Double) -> Double {
            guard let value, value.isFinite else { return fallback }
            return min(max(Double(value), 0), 1)
        }
        self.init(red: part(srgb?.redComponent, 1), green: part(srgb?.greenComponent, 1),
                  blue: part(srgb?.blueComponent, 1), alpha: part(srgb?.alphaComponent, 1))
    }

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }
}

extension Binding where Value == FloatingCameraColor {
    var swiftUIColor: Binding<Color> {
        Binding<Color>(get: { wrappedValue.color }, set: { wrappedValue = FloatingCameraColor($0) })
    }
}

// MARK: - Position

/// One entry of the Position picker. Custom is shown after the bubble was dragged and cannot be chosen.
struct FloatingCameraPositionChoice: Hashable, Identifiable {
    var corner: FloatingCameraCornerPreset?

    static let all = FloatingCameraCornerPreset.allCases.map { FloatingCameraPositionChoice(corner: $0) } + [FloatingCameraPositionChoice(corner: nil)]

    var id: String { corner?.rawValue ?? "custom" }
    var title: String { corner?.title ?? "Custom" }
    var isSelectable: Bool { corner != nil }
}

// MARK: - Fonts

enum FloatingCameraFonts {
    /// Installed font families, sorted; read off the main thread because the first call can take a moment.
    static func installedFamilies() async -> [String] {
        await Task.detached(priority: .utility) {
            let names = CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []
            return names.filter { !$0.hasPrefix(".") }.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        }.value
    }

    /// The families to list: the installed ones, with the saved one kept in so the picker always has a match.
    static func options(installed: [String], selected: String?) -> [String] {
        guard let selected, !installed.contains(selected) else { return installed }
        return [selected] + installed
    }
}
