import CoreGraphics
import Foundation

// Pure model for the floating camera bubble. Nothing here touches AppKit windows, the camera or the
// main thread, so all of it is covered by unit tests. Geometry lives in FloatingCameraGeometry.swift.

private extension KeyedDecodingContainer {
    /// A stored value, or `fallback` when it is missing or damaged.
    func value<T: Decodable>(_ key: Key, _ fallback: T) -> T { (try? decodeIfPresent(T.self, forKey: key)) ?? fallback }
}

private func clamp<T: BinaryFloatingPoint>(_ value: T, _ range: ClosedRange<T>, fallback: T) -> T {
    guard value.isFinite else { return fallback }
    return min(max(value, range.lowerBound), range.upperBound)
}

// MARK: - Shape

enum FloatingCameraShape: String, CaseIterable, Identifiable, Codable, Sendable {
    case circle, squircle, square, rectangle

    var id: String { rawValue }

    var title: String {
        switch self {
        case .circle: "Circle"
        case .squircle: "Squircle"
        case .square: "Square"
        case .rectangle: "Rectangle"
        }
    }

    var symbol: String {
        switch self {
        case .circle: "circle"
        case .squircle: "app"
        case .square: "square"
        case .rectangle: "rectangle"
        }
    }

    /// The circle and the square are always 1:1; the others take any ratio.
    var allowsAspect: Bool { self == .squircle || self == .rectangle }
    var hasCornerRadius: Bool { self == .square || self == .rectangle }

    init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .squircle
    }
}

/// Width to height for the landscape orientation.
enum FloatingCameraAspect: String, CaseIterable, Identifiable, Codable, Sendable {
    case square = "1:1", threeTwo = "3:2", fourThree = "4:3", sixteenNine = "16:9"

    var id: String { rawValue }
    var title: String { rawValue }
    var ratio: CGFloat {
        switch self {
        case .square: 1
        case .threeTwo: 3.0 / 2.0
        case .fourThree: 4.0 / 3.0
        case .sixteenNine: 16.0 / 9.0
        }
    }

    init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .square
    }
}

enum FloatingCameraOrientation: String, CaseIterable, Identifiable, Codable, Sendable {
    case landscape, portrait
    var id: String { rawValue }
    var title: String { self == .landscape ? "Landscape" : "Portrait" }

    init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .landscape
    }
}

enum FloatingCameraCornerPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case topLeft, topRight, bottomLeft, bottomRight
    var id: String { rawValue }
    var title: String {
        switch self {
        case .topLeft: "Top Left"
        case .topRight: "Top Right"
        case .bottomLeft: "Bottom Left"
        case .bottomRight: "Bottom Right"
        }
    }
}

enum FloatingCameraSize: CGFloat, CaseIterable, Identifiable, Sendable {
    case small = 160, medium = 240, large = 360

    var id: CGFloat { rawValue }
    var height: CGFloat { rawValue }
    var title: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        }
    }

    /// The preset that equals `height`, or nil when the bubble has a custom size.
    static func matching(height: CGFloat) -> FloatingCameraSize? {
        allCases.first { abs($0.height - height) < 1 }
    }

    /// Next preset for a double click: the next larger one, wrapping from Large back to Small.
    static func next(after height: CGFloat) -> FloatingCameraSize {
        allCases.first { $0.height > height + 1 } ?? .small
    }
}

// MARK: - Look

/// Plain sRGB components, so colors persist as numbers.
struct FloatingCameraColor: Codable, Equatable, Sendable {
    var red: Double, green: Double, blue: Double, alpha: Double

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func part(_ key: CodingKeys, _ fallback: Double) -> Double {
            let v: Double = c.value(key, fallback)
            return v.isFinite ? min(max(v, 0), 1) : fallback
        }
        red = part(.red, 1); green = part(.green, 1); blue = part(.blue, 1); alpha = part(.alpha, 1)
    }

    static let white = FloatingCameraColor(red: 1, green: 1, blue: 1)
    static let black = FloatingCameraColor(red: 0, green: 0, blue: 0)
    var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
}

struct FloatingCameraImageAdjustments: Codable, Equatable, Sendable {
    static let brightnessRange: ClosedRange<CGFloat> = -0.5...0.5
    static let contrastRange: ClosedRange<CGFloat> = 0.5...1.5
    static let saturationRange: ClosedRange<CGFloat> = 0...2
    /// Degrees.
    static let hueRange: ClosedRange<CGFloat> = -180...180
    static let tintStrengthRange: ClosedRange<CGFloat> = 0...1

    var brightness: CGFloat = 0
    var contrast: CGFloat = 1
    var saturation: CGFloat = 1
    var hue: CGFloat = 0
    /// Multiplied into the image; strength 0 is no tint.
    var tint: FloatingCameraColor = .white
    var tintStrength: CGFloat = 0

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        brightness = c.value(.brightness, 0); contrast = c.value(.contrast, 1); saturation = c.value(.saturation, 1)
        hue = c.value(.hue, 0); tint = c.value(.tint, .white); tintStrength = c.value(.tintStrength, 0)
        normalize()
    }

    mutating func normalize() {
        brightness = clamp(brightness, Self.brightnessRange, fallback: 0)
        contrast = clamp(contrast, Self.contrastRange, fallback: 1)
        saturation = clamp(saturation, Self.saturationRange, fallback: 1)
        hue = clamp(hue, Self.hueRange, fallback: 0)
        tintStrength = clamp(tintStrength, Self.tintStrengthRange, fallback: 0)
    }

    /// True while the image needs no processing, so the cheap preview layer can be used.
    var isNeutral: Bool {
        abs(brightness) < 0.001 && abs(contrast - 1) < 0.001 && abs(saturation - 1) < 0.001
            && abs(hue) < 0.1 && tintStrength < 0.001
    }
}

enum FloatingCameraLabelPosition: String, CaseIterable, Identifiable, Codable, Sendable {
    case below, above, insideBottom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .below: "Below"
        case .above: "Above"
        case .insideBottom: "Inside"
        }
    }
    var isOutside: Bool { self != .insideBottom }

    init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .below
    }
}

struct FloatingCameraLabel: Codable, Equatable, Sendable {
    static let maxLength = 30
    static let sizeRange: ClosedRange<CGFloat> = 10...48

    var enabled = false
    var text = ""
    /// nil is the system rounded font.
    var fontFamily: String?
    var fontSize: CGFloat = 14
    var bold = false
    var textColor: FloatingCameraColor = .white
    var backgroundColor = FloatingCameraColor(red: 0, green: 0, blue: 0, alpha: 0.55)
    var position: FloatingCameraLabelPosition = .below

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = c.value(.enabled, false); text = c.value(.text, "")
        fontFamily = c.value(.fontFamily, String?.none); fontSize = c.value(.fontSize, 14); bold = c.value(.bold, false)
        textColor = c.value(.textColor, .white)
        backgroundColor = c.value(.backgroundColor, FloatingCameraColor(red: 0, green: 0, blue: 0, alpha: 0.55))
        position = c.value(.position, .below)
        normalize()
    }

    mutating func normalize() {
        if text.count > Self.maxLength { text = String(text.prefix(Self.maxLength)) }
        text = text.replacingOccurrences(of: "\n", with: " ")
        fontSize = clamp(fontSize, Self.sizeRange, fallback: 14)
        if fontFamily?.isEmpty == true { fontFamily = nil }
    }

    var displayText: String { text.trimmingCharacters(in: .whitespaces) }
    /// Empty text shows nothing.
    var isVisible: Bool { enabled && !displayText.isEmpty }
}

struct FloatingCameraHoverFade: Codable, Equatable, Sendable {
    static let opacityRange: ClosedRange<CGFloat> = 0.1...0.9
    var enabled = false
    var opacity: CGFloat = 0.3

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = c.value(.enabled, false); opacity = c.value(.opacity, 0.3)
        normalize()
    }
    mutating func normalize() { opacity = clamp(opacity, Self.opacityRange, fallback: 0.3) }
}

/// Decides when the bubble fades: only after the pointer rested on it for a while, so it can be grabbed right away.
struct FloatingCameraFadeGate: Equatable {
    static let dwell: TimeInterval = 1.5
    private(set) var enteredAt: TimeInterval?
    private(set) var isFaded = false
    private var wasHeld = false

    /// `held` is a drag in progress or the Command key: both keep the bubble solid and restart the wait.
    /// Returns when to check again, or nil when nothing is pending.
    mutating func update(enabled: Bool, over: Bool, held: Bool, now: TimeInterval) -> TimeInterval? {
        guard enabled, over else { self = Self(); return nil }
        guard !held else { enteredAt = now; isFaded = false; wasHeld = true; return nil }
        // Letting go starts the wait again, however long it was held.
        let start = wasHeld ? now : enteredAt ?? now
        wasHeld = false
        enteredAt = start
        isFaded = now - start >= Self.dwell
        return isFaded ? nil : start + Self.dwell - now
    }
}

// MARK: - Settings

struct FloatingCameraSettings: Codable, Equatable, Sendable {
    static let zoomRange: ClosedRange<CGFloat> = 1...3
    static let borderWidthRange: ClosedRange<CGFloat> = 0...12
    static let cornerRadiusRange: ClosedRange<CGFloat> = 0...0.5

    var shape: FloatingCameraShape = .squircle
    var aspect: FloatingCameraAspect = .square
    /// Meaningless for 1:1.
    var orientation: FloatingCameraOrientation = .landscape
    /// Fraction of the short side; used by the square and the rectangle.
    var cornerRadius: CGFloat = 0.12
    /// Height of the bubble itself, 100...900.
    var height: CGFloat = FloatingCameraSize.medium.height
    /// Centre of the bubble in screen coordinates; nil until it has been placed.
    var center: CGPoint?
    /// The screen corner the bubble is pinned to; nil means a custom position.
    var corner: FloatingCameraCornerPreset? = .bottomRight
    /// nil means automatic.
    var cameraID: String?
    /// Off: the bubble shows what the camera and other people see.
    var mirrored = false
    var showInMenuBar = true
    var zoom: CGFloat = 1
    var borderWidth: CGFloat = 0
    var borderColor: FloatingCameraColor = .white
    var shadow = true
    var image = FloatingCameraImageAdjustments()
    var label = FloatingCameraLabel()
    var hoverFade = FloatingCameraHoverFade()

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = FloatingCameraSettings()
        shape = c.value(.shape, d.shape); aspect = c.value(.aspect, d.aspect); orientation = c.value(.orientation, d.orientation)
        cornerRadius = c.value(.cornerRadius, d.cornerRadius); height = c.value(.height, d.height)
        center = c.value(.center, CGPoint?.none); corner = c.value(.corner, FloatingCameraCornerPreset?.none)
        cameraID = c.value(.cameraID, String?.none); mirrored = c.value(.mirrored, d.mirrored); showInMenuBar = c.value(.showInMenuBar, true)
        zoom = c.value(.zoom, 1); borderWidth = c.value(.borderWidth, 0); borderColor = c.value(.borderColor, .white)
        shadow = c.value(.shadow, true); image = c.value(.image, d.image); label = c.value(.label, d.label)
        hoverFade = c.value(.hoverFade, d.hoverFade)
        normalize()
    }

    /// Puts every value inside its range; damaged numbers fall back to the default.
    mutating func normalize() {
        cornerRadius = clamp(cornerRadius, Self.cornerRadiusRange, fallback: 0.12)
        height = clamp(height, FloatingCameraGeometry.minHeight...FloatingCameraGeometry.maxHeight, fallback: FloatingCameraSize.medium.height)
        zoom = clamp(zoom, Self.zoomRange, fallback: 1)
        borderWidth = clamp(borderWidth, Self.borderWidthRange, fallback: 0)
        if let c = center, !(c.x.isFinite && c.y.isFinite) { center = nil }
        if cameraID?.isEmpty == true { cameraID = nil }
        image.normalize(); label.normalize(); hoverFade.normalize()
    }

    /// A 1:1 rectangle is the square, so picking one picks the other.
    mutating func choose(shape new: FloatingCameraShape) {
        shape = new
        if new == .square { aspect = .square }
        if new == .rectangle, aspect == .square { aspect = .fourThree }
    }

    mutating func choose(aspect new: FloatingCameraAspect) {
        aspect = new
        if shape == .rectangle, new == .square { shape = .square }
    }

    /// Width divided by height. The circle, the square and 1:1 are square; portrait turns the ratio around.
    var aspectRatio: CGFloat {
        if !shape.allowsAspect || aspect == .square { return 1 }
        return orientation == .landscape ? aspect.ratio : 1 / aspect.ratio
    }

    var outline: FloatingCameraOutline { FloatingCameraOutline(shape: shape, cornerRadius: cornerRadius) }
    var size: CGSize { FloatingCameraGeometry.size(ratio: aspectRatio, height: height) }

    mutating func resetImage() { image = FloatingCameraImageAdjustments() }
}

// MARK: - Store

/// Persists the settings as one JSON value. Whether the camera is on is deliberately not saved: it always starts off.
struct FloatingCameraSettingsStore {
    var defaults: UserDefaults = .standard

    static let key = "floatingCamera.settings.v2"

    func load() -> FloatingCameraSettings {
        if let data = defaults.data(forKey: Self.key), let settings = try? JSONDecoder().decode(FloatingCameraSettings.self, from: data) {
            return settings
        }
        return FloatingCameraSettings()
    }

    func save(_ settings: FloatingCameraSettings) {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: Self.key) }
    }
}
