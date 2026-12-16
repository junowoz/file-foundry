import AppKit
import CoreGraphics
import Observation

// MARK: - Settings

/// The ring light's look. Every value is clamped on the way in, so a hand-edited preference cannot break the panel.
/// Whether the light is on is deliberately not stored: it always starts off.
struct RingLightSettings: Equatable, Sendable {
    static let temperatureRange = 0.0...1.0
    static let brightnessRange = 0.1...1.0
    static let widthRange = 0.02...0.25
    static let glowRange = 0.0...1.0

    /// `CGDisplayCreateUUIDFromDisplayID` string of the chosen display; nil follows the display with the menu bar.
    /// The UUID survives reboots and re-plugging, unlike a `CGDirectDisplayID`.
    var displayID: String?
    /// 0 warm amber, 0.5 neutral white, 1 cool blue.
    var temperature = 0.5 { didSet { temperature = Self.clamp(temperature, Self.temperatureRange, fallback: 0.5) } }
    var brightness = 0.9 { didSet { brightness = Self.clamp(brightness, Self.brightnessRange, fallback: 0.9) } }
    /// Thickness of the frame as a fraction of the display's short side.
    var width = 0.08 { didSet { width = Self.clamp(width, Self.widthRange, fallback: 0.08) } }
    /// Softness of the inner edge, 0 hard to 1 fading across the whole frame.
    var glow = 0.5 { didSet { glow = Self.clamp(glow, Self.glowRange, fallback: 0.5) } }

    init(displayID: String? = nil, temperature: Double = 0.5, brightness: Double = 0.9, width: Double = 0.08, glow: Double = 0.5) {
        self.displayID = displayID?.isEmpty == true ? nil : displayID
        self.temperature = Self.clamp(temperature, Self.temperatureRange, fallback: 0.5)
        self.brightness = Self.clamp(brightness, Self.brightnessRange, fallback: 0.9)
        self.width = Self.clamp(width, Self.widthRange, fallback: 0.08)
        self.glow = Self.clamp(glow, Self.glowRange, fallback: 0.5)
    }

    static func clamp(_ value: Double, _ range: ClosedRange<Double>, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    private enum Key {
        static let display = "ringLight.displayID"
        static let temperature = "ringLight.temperature"
        static let brightness = "ringLight.brightness"
        static let width = "ringLight.width"
        static let glow = "ringLight.glow"
    }

    static func load(from defaults: UserDefaults = .standard) -> RingLightSettings {
        func number(_ key: String, _ fallback: Double) -> Double { defaults.object(forKey: key) as? Double ?? fallback }
        return RingLightSettings(displayID: defaults.string(forKey: Key.display),
                                 temperature: number(Key.temperature, 0.5), brightness: number(Key.brightness, 0.9),
                                 width: number(Key.width, 0.08), glow: number(Key.glow, 0.5))
    }

    func save(to defaults: UserDefaults = .standard) {
        if let displayID { defaults.set(displayID, forKey: Key.display) } else { defaults.removeObject(forKey: Key.display) }
        defaults.set(temperature, forKey: Key.temperature)
        defaults.set(brightness, forKey: Key.brightness)
        defaults.set(width, forKey: Key.width)
        defaults.set(glow, forKey: Key.glow)
    }
}

// MARK: - Pure color and geometry

struct RingLightColor: Equatable, Sendable {
    var red: Double
    var green: Double
    var blue: Double

    private static let warm = RingLightColor(red: 1.0, green: 0.66, blue: 0.30)
    private static let neutral = RingLightColor(red: 1, green: 1, blue: 1)
    private static let cool = RingLightColor(red: 0.58, green: 0.76, blue: 1.0)

    /// 0 warm amber ... 0.5 white ... 1 cool blue, in sRGB. Out-of-range input is clamped.
    static func from(temperature: Double) -> RingLightColor {
        let t = RingLightSettings.clamp(temperature, 0...1, fallback: 0.5)
        let (from, to, amount) = t < 0.5 ? (warm, neutral, t * 2) : (neutral, cool, (t - 0.5) * 2)
        return RingLightColor(red: from.red + (to.red - from.red) * amount,
                              green: from.green + (to.green - from.green) * amount,
                              blue: from.blue + (to.blue - from.blue) * amount)
    }

    var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
}

/// Where the frame is lit. The light is solid at the display edge and fades toward the inner rounded rectangle.
struct RingLightGeometry: Equatable, Sendable {
    var size: CGSize
    var width: Double
    var glow: Double

    var thickness: Double { max(0, min(size.width, size.height) * width) }
    /// Rounded inner corners, like the reference: the radius grows with the frame.
    var cornerRadius: Double { min(thickness * 0.9, min(size.width, size.height) / 2 - thickness) .clamped(atLeast: 0) }
    /// Width of the fade at the inner edge; at least about a pixel so a hard edge is not jagged.
    var feather: Double { max(1.5, thickness * glow) }

    /// Distance from a point to the inner rounded rectangle, positive outside it (inside the lit frame).
    func distanceOutsideInnerRect(x: Double, y: Double) -> Double {
        let halfW = size.width / 2 - thickness
        let halfH = size.height / 2 - thickness
        let qx = abs(x - size.width / 2) - (halfW - cornerRadius)
        let qy = abs(y - size.height / 2) - (halfH - cornerRadius)
        let outside = (max(qx, 0) * max(qx, 0) + max(qy, 0) * max(qy, 0)).squareRoot()
        return outside + min(max(qx, qy), 0) - cornerRadius
    }

    /// 0 in the middle of the display, 1 along the edges.
    func alpha(x: Double, y: Double) -> Double {
        let t = min(max(distanceOutsideInnerRect(x: x, y: y) / feather, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Mask resolution: the light is blurry by nature, so a bitmap of at most `maxPixels` on the long side is stretched.
    func bitmapSize(maxPixels: Int = 800) -> (width: Int, height: Int) {
        let longSide = max(size.width, size.height)
        guard longSide > 0 else { return (1, 1) }
        let scale = min(1, Double(maxPixels) / longSide)
        return (max(1, Int((size.width * scale).rounded())), max(1, Int((size.height * scale).rounded())))
    }
}

private extension Double {
    func clamped(atLeast minimum: Double) -> Double { Swift.max(self, minimum) }
}

enum RingLightRenderer {
    /// White with the frame's alpha, premultiplied. Used as a layer mask, so color and brightness never need a re-render.
    static func mask(for geometry: RingLightGeometry, maxPixels: Int = 800) -> CGImage? {
        let (w, h) = geometry.bitmapSize(maxPixels: maxPixels)
        let scaleX = geometry.size.width / Double(w)
        let scaleY = geometry.size.height / Double(h)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        for row in 0..<h {
            for column in 0..<w {
                let a = geometry.alpha(x: (Double(column) + 0.5) * scaleX, y: (Double(row) + 0.5) * scaleY)
                let byte = UInt8((a * 255).rounded())
                let i = (row * w + column) * 4
                pixels[i] = byte; pixels[i + 1] = byte; pixels[i + 2] = byte; pixels[i + 3] = byte
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

// MARK: - Displays

struct RingLightDisplay: Equatable, Sendable, Identifiable {
    var id: String   // display UUID
    var name: String
    var frame: CGRect

    /// The saved display if it is still connected, else the first (the one with the menu bar).
    static func pick(_ id: String?, from displays: [RingLightDisplay]) -> RingLightDisplay? {
        if let id, let match = displays.first(where: { $0.id == id }) { return match }
        return displays.first
    }

    @MainActor static func connected() -> [RingLightDisplay] {
        NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue(),
                  let string = CFUUIDCreateString(nil, uuid) as String? else { return nil }
            return RingLightDisplay(id: string, name: screen.localizedName, frame: screen.frame)
        }
    }
}

// MARK: - Panel

/// One borderless, click-through panel over the whole display.
final class RingLightPanel: NSPanel {
    /// Just below the camera bubble (`.statusBar`, 25) and above normal windows and the Dock.
    static let windowLevel = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)

    private let colorLayer = CALayer()
    private let maskLayer = CALayer()

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = Self.windowLevel
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        canHide = false
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        // Recorders that honour this leave the light out. ScreenCaptureKit on recent macOS may ignore it.
        sharingType = .none
        setAccessibilityElement(false)

        let view = NSView()
        view.wantsLayer = true
        view.layer?.addSublayer(colorLayer)
        colorLayer.mask = maskLayer
        maskLayer.contentsGravity = .resize
        contentView = view
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Cheap: only layer properties change.
    func applyLook(_ settings: RingLightSettings) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        colorLayer.backgroundColor = RingLightColor.from(temperature: settings.temperature).cgColor
        colorLayer.opacity = Float(settings.brightness)
        CATransaction.commit()
    }

    /// Rebuilds the mask bitmap; only needed when the frame's shape or the display size changes.
    func applyShape(_ geometry: RingLightGeometry) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        colorLayer.frame = CGRect(origin: .zero, size: geometry.size)
        maskLayer.frame = colorLayer.bounds
        maskLayer.contents = RingLightRenderer.mask(for: geometry)
        CATransaction.commit()
    }
}

// MARK: - Controller

@MainActor @Observable
final class RingLightController {
    static let shared = RingLightController()

    var settings: RingLightSettings {
        didSet {
            guard settings != oldValue else { return }
            settings.save(to: defaults)
            if isOn { refresh(shapeChanged: shapeKey(settings) != shapeKey(oldValue)) }
        }
    }
    private(set) var isOn = false
    /// Connected displays, refreshed while the light is on and when the settings view asks.
    private(set) var displays: [RingLightDisplay] = []

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var panel: RingLightPanel?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var lastGeometry: RingLightGeometry?
    @ObservationIgnored private var generation = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = .load(from: defaults)
    }

    func toggle() { isOn ? hide() : show() }

    func reloadDisplays() { displays = RingLightDisplay.connected() }

    func show() {
        guard !isOn else { return }
        isOn = true
        generation += 1
        let panel = self.panel ?? RingLightPanel()
        self.panel = panel
        lastGeometry = nil
        refresh(shapeChanged: true)
        panel.alphaValue = Self.reduceMotion ? 1 : 0
        panel.orderFrontRegardless()
        fade(panel, to: 1)
        // Display changes only matter while the light is up, so nothing is observed otherwise.
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh(shapeChanged: false) }
        }
    }

    func hide() {
        guard isOn, let panel else { return }
        isOn = false
        generation += 1
        let token = generation
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        fade(panel, to: 0) { [weak self] in
            guard let self, self.generation == token else { return }
            panel.orderOut(nil)
        }
    }

    private static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func fade(_ panel: RingLightPanel, to alpha: CGFloat, completion: (@MainActor () -> Void)? = nil) {
        guard !Self.reduceMotion else {
            panel.alphaValue = alpha
            completion?()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            panel.animator().alphaValue = alpha
        } completionHandler: {
            MainActor.assumeIsolated { completion?() }
        }
    }

    private func shapeKey(_ s: RingLightSettings) -> [Double] { [s.width, s.glow] }

    /// Picks the display, refits the panel and updates the layers. Skips the bitmap when nothing about the shape changed.
    private func refresh(shapeChanged: Bool) {
        guard let panel else { return }
        reloadDisplays()
        guard let display = RingLightDisplay.pick(settings.displayID, from: displays) else { return }
        if panel.frame != display.frame { panel.setFrame(display.frame, display: false) }
        let geometry = RingLightGeometry(size: display.frame.size, width: settings.width, glow: settings.glow)
        if shapeChanged || geometry != lastGeometry {
            panel.applyShape(geometry)
            lastGeometry = geometry
        }
        panel.applyLook(settings)
    }
}
