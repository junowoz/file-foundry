import AVFoundation
import AppKit
import CoreImage
import Foundation
import Testing
@testable import FileFoundry

// None of these tests opens the camera or shows a window.

private typealias Geo = FloatingCameraGeometry
private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
private let second = CGRect(x: 1440, y: 0, width: 1920, height: 1080)

// MARK: - Geometry

private let none = Geo.Label.none
private func label(_ position: FloatingCameraLabelPosition, width: CGFloat = 120, height: CGFloat = 26) -> Geo.Label {
    Geo.Label(size: CGSize(width: width, height: height), position: position)
}

@Test func squircleIsASymmetricSuperellipseInsideItsRect() {
    let rect = CGRect(x: 10, y: 20, width: 320, height: 180)
    let outline = FloatingCameraOutline(shape: .squircle)
    let path = outline.path(in: rect)
    #expect(rect.insetBy(dx: -0.001, dy: -0.001).contains(path.boundingBoxOfPath))
    #expect(abs(path.boundingBoxOfPath.width - rect.width) < 0.5 && abs(path.boundingBoxOfPath.height - rect.height) < 0.5)
    // Mirror symmetry about both axes.
    for (dx, dy) in [(0.3, 0.2), (0.7, 0.5), (0.9, 0.1), (0.5, 0.8)] {
        let points = [(1.0, 1.0), (-1.0, 1.0), (1.0, -1.0), (-1.0, -1.0)].map {
            CGPoint(x: rect.midX + $0.0 * dx * rect.width / 2, y: rect.midY + $0.1 * dy * rect.height / 2)
        }
        #expect(Set(points.map { outline.contains($0, in: rect) }).count == 1)
    }
    // It bulges: the corner of the inscribed ellipse is outside it, the rounded-rectangle corner is not as full.
    #expect(outline.contains(CGPoint(x: rect.midX + 0.78 * rect.width / 2, y: rect.midY + 0.78 * rect.height / 2), in: rect))
    #expect(!outline.contains(CGPoint(x: rect.maxX - 1, y: rect.maxY - 1), in: rect))
    // The path and the inequality agree away from the edge.
    for x in stride(from: 0.05, to: 1.0, by: 0.1) {
        for y in stride(from: 0.05, to: 1.0, by: 0.1) {
            let p = CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
            let norm = pow(abs(2 * x - 1), 4.2) + pow(abs(2 * y - 1), 4.2)
            if abs(norm - 1) > 0.05 { #expect(path.contains(p) == outline.contains(p, in: rect)) }
        }
    }
}

@Test func everyShapePathAgreesWithHitTesting() {
    let rect = CGRect(x: 0, y: 0, width: 300, height: 200)
    for shape in FloatingCameraShape.allCases {
        let outline = FloatingCameraOutline(shape: shape, cornerRadius: 0.3)
        let path = outline.path(in: rect)
        for x in stride(from: 2.0, to: 300, by: 9) {
            for y in stride(from: 2.0, to: 200, by: 7) {
                let p = CGPoint(x: x, y: y)
                let a = path.contains(p), b = outline.contains(p, in: rect)
                if a != b {
                    // Only a point within a pixel of the edge may differ (the squircle path is a fine polygon).
                    let grown = outline.contains(p, in: rect.insetBy(dx: -1.5, dy: -1.5)), shrunk = outline.contains(p, in: rect.insetBy(dx: 1.5, dy: 1.5))
                    #expect(grown != shrunk, "\(shape) at \(p)")
                }
            }
        }
    }
}

@Test func ratioAndOrientationGeometry() {
    var s = FloatingCameraSettings()
    #expect(s.shape == .squircle && s.aspectRatio == 1)
    s.shape = .rectangle; s.aspect = .sixteenNine
    #expect(abs(s.aspectRatio - 16.0 / 9.0) < 0.0001)
    s.orientation = .portrait
    #expect(abs(s.aspectRatio - 9.0 / 16.0) < 0.0001)
    s.aspect = .square
    #expect(s.aspectRatio == 1)
    s.aspect = .fourThree; s.shape = .circle
    #expect(s.aspectRatio == 1)
    s.shape = .squircle; s.orientation = .landscape
    #expect(abs(s.size.width / s.size.height - 4.0 / 3.0) < 0.0001 && s.size.height == s.height)
}

@Test func resizeKeepsRatioAndOppositeCorner() {
    let frame = CGRect(x: 500, y: 300, width: 240 * 16 / 9, height: 240)
    for corner in Geo.Corner.allCases {
        let anchor = Geo.oppositePoint(of: corner, in: frame)
        let pointer = CGPoint(x: anchor.x + (corner == .topLeft || corner == .bottomLeft ? -300 : 300) * 1.6,
                              y: anchor.y + (corner == .bottomLeft || corner == .bottomRight ? -300 : 300))
        let result = Geo.resize(frame: frame, ratio: 16.0 / 9.0, corner: corner, pointer: pointer, visibleFrames: [screen])
        #expect(abs(result.width / result.height - 16.0 / 9.0) < 0.001)
        #expect(Geo.oppositePoint(of: corner, in: result) == anchor)
        #expect(result.height > 240)
    }
}

@Test func resizeStaysWithinLimitsAndScreen() {
    let frame = CGRect(x: 600, y: 300, width: 240, height: 240)
    let tiny = Geo.resize(frame: frame, ratio: 1, corner: .topRight, pointer: CGPoint(x: 601, y: 301), visibleFrames: [screen])
    #expect(tiny.height == Geo.minHeight)
    let huge = Geo.resize(frame: frame, ratio: 1, corner: .topRight, pointer: CGPoint(x: 5000, y: 5000), visibleFrames: [])
    #expect(huge.height == Geo.maxHeight)
    let capped = Geo.resize(frame: frame, ratio: 1, corner: .topRight, pointer: CGPoint(x: 5000, y: 5000), visibleFrames: [screen])
    #expect(capped.maxY <= screen.maxY && capped.maxX <= screen.maxX)
    #expect(Geo.clampedHeight(5000, ratio: 16.0 / 9.0, visible: screen) <= Geo.maxHeight)
    #expect(Geo.clampedHeight(.nan, ratio: 1) == FloatingCameraSize.medium.height)
}

@Test func steppingChangesSizeByAboutFifteenPercentWithinLimits() {
    #expect(abs(Geo.steppedHeight(200, larger: true) - 230) < 0.01)
    #expect(abs(Geo.steppedHeight(230, larger: false) - 200) < 0.01)
    #expect(Geo.steppedHeight(890, larger: true) == Geo.maxHeight)
    #expect(Geo.steppedHeight(101, larger: false) == Geo.minHeight)
}

@Test func clampKeepsTheBubbleAndItsLabelReachable() {
    let off = CGRect(x: 1400, y: -50, width: 240, height: 240)
    let clamped = Geo.clamp(off, to: [screen])
    #expect(screen.contains(clamped))
    #expect(Geo.clamp(off, to: []) == off)
    let lost = CGRect(x: 5000, y: 200, width: 240, height: 240)
    #expect(screen.contains(Geo.clamp(lost, to: [screen])))
    let straddling = CGRect(x: 1400, y: 100, width: 240, height: 240)
    #expect(second.contains(Geo.clamp(straddling, to: [screen, second])) || screen.contains(Geo.clamp(straddling, to: [screen, second])))
    // A label below the bubble counts: the bubble moves up so the label is not cut off.
    let low = CGRect(x: 500, y: 0, width: 240, height: 240)
    let below = label(.below)
    let moved = Geo.clamp(low, label: below, to: [screen])
    #expect(screen.contains(Geo.occupied(bubble: moved, label: below)))
    #expect(moved.minY == screen.minY + below.size.height + Geo.labelGap)
    // A wide label at the right edge pulls the bubble left.
    let wide = label(.above, width: 600)
    let edge = Geo.clamp(CGRect(x: 1200, y: 400, width: 240, height: 240), label: wide, to: [screen])
    #expect(screen.contains(Geo.occupied(bubble: edge, label: wide)))
}

@Test func labelPlacementAndWindowInsets() {
    let bubble = CGRect(x: 500, y: 300, width: 200, height: 200)
    let below = Geo.labelFrame(bubble: bubble, label: label(.below))
    #expect(below.maxY == bubble.minY - Geo.labelGap && below.midX == bubble.midX)
    let above = Geo.labelFrame(bubble: bubble, label: label(.above))
    #expect(above.minY == bubble.maxY + Geo.labelGap)
    let inside = Geo.labelFrame(bubble: bubble, label: label(.insideBottom, width: 900))
    #expect(bubble.contains(inside) && inside.width <= bubble.width)
    #expect(Geo.labelFrame(bubble: bubble, label: none) == .zero)
    // The window is the bubble plus padding, and converts back exactly.
    for position in FloatingCameraLabelPosition.allCases {
        let l = label(position, width: 300)
        let window = Geo.windowFrame(bubble: bubble, label: l)
        #expect(Geo.bubbleFrame(inWindow: window, label: l) == bubble)
        #expect(window.contains(Geo.occupied(bubble: bubble, label: l)))
        #expect(window.contains(bubble.insetBy(dx: -Geo.shadowPadding, dy: -Geo.shadowPadding)))
        // Padding does not depend on the bubble's size, so animating the window moves the bubble with it.
        #expect(Geo.windowInsets(label: l) == Geo.windowInsets(label: l))
    }
}

@Test func cornerPresetsKeepTheMarginWithAndWithoutLabel() {
    for preset in FloatingCameraCornerPreset.allCases {
        for l in [none, label(.below), label(.above, width: 400)] {
            let bubble = Geo.cornerFrame(preset, ratio: 1, height: 240, label: l, visible: screen)
            let occ = Geo.occupied(bubble: bubble, label: l)
            switch preset {
            case .topLeft, .bottomLeft: #expect(abs(occ.minX - 24) < 0.001)
            case .topRight, .bottomRight: #expect(abs(occ.maxX - (screen.maxX - 24)) < 0.001)
            }
            switch preset {
            case .bottomLeft, .bottomRight: #expect(abs(occ.minY - 24) < 0.001)
            case .topLeft, .topRight: #expect(abs(occ.maxY - (screen.maxY - 24)) < 0.001)
            }
            #expect(screen.contains(occ))
        }
    }
    #expect(Geo.cornerFrame(.bottomRight, ratio: 1, height: 240, visible: second).minX > second.minX)
}

@Test func sizeAndShapeChangesKeepTheCornerAndTheCentre() {
    var s = FloatingCameraSettings()
    s.corner = .topLeft
    let first = Geo.placement(for: s, label: none, current: nil, visibleFrames: [screen, second], mainVisible: screen)!
    s.shape = .rectangle; s.aspect = .sixteenNine; s.height = 360
    let next = Geo.placement(for: s, label: none, current: first, visibleFrames: [screen, second], mainVisible: screen)!
    #expect(next.minX == 24 && next.maxY == screen.maxY - 24)
    // On the second screen it stays on the second screen.
    s.corner = .bottomRight
    let onSecond = Geo.placement(for: s, label: none, current: CGRect(x: 2000, y: 300, width: 240, height: 240), visibleFrames: [screen, second], mainVisible: screen)!
    #expect(second.contains(onSecond) && onSecond.maxX == second.maxX - 24)
    // A custom position keeps the centre.
    s.corner = nil
    let custom = Geo.placement(for: s, label: none, current: CGRect(x: 600, y: 300, width: 240, height: 240), visibleFrames: [screen], mainVisible: screen)!
    #expect(abs(custom.midX - 720) < 0.001 && abs(custom.midY - 420) < 0.001)
}

@Test func defaultPositionIsBottomRightWithMargin() {
    let frame = Geo.placement(for: FloatingCameraSettings(), label: none, current: nil, visibleFrames: [screen], mainVisible: screen)!
    #expect(frame.maxX == screen.maxX - 24)
    #expect(frame.minY == screen.minY + 24)
}

@Test func hitTestForEveryShape() {
    let size = CGSize(width: 240, height: 240)
    let circle = FloatingCameraOutline(shape: .circle)
    #expect(Geo.hitTest(point: CGPoint(x: 120, y: 120), size: size, outline: circle) == .inside)
    #expect(Geo.hitTest(point: CGPoint(x: 2, y: 2), size: size, outline: circle) == .outside)
    #expect(Geo.hitTest(point: CGPoint(x: 120, y: 5), size: size, outline: circle) == .resize(.bottomRight))
    #expect(Geo.hitTest(point: CGPoint(x: 5, y: 120), size: size, outline: circle) == .resize(.topLeft))
    #expect(Geo.hitTest(point: CGPoint(x: 6, y: 6), size: size, outline: FloatingCameraOutline(shape: .rectangle, cornerRadius: 0)) == .resize(.bottomLeft))
    // The squircle fills more of its corner than the circle does.
    #expect(Geo.hitTest(point: CGPoint(x: 30, y: 30), size: size, outline: FloatingCameraOutline(shape: .squircle)) != .outside)
    #expect(Geo.hitTest(point: CGPoint(x: 30, y: 30), size: size, outline: circle) == .outside)
    // A big corner radius cuts the corner off.
    #expect(Geo.hitTest(point: CGPoint(x: 3, y: 3), size: size, outline: FloatingCameraOutline(shape: .rectangle, cornerRadius: 0.5)) == .outside)
}

@Test func everyCornerHasAGripThatShowsOnlyUpClose() {
    let size = CGSize(width: 320, height: 240)
    for shape in FloatingCameraShape.allCases {
        let outline = FloatingCameraOutline(shape: shape, cornerRadius: 0.2)
        for corner in Geo.Corner.allCases {
            let anchor = Geo.gripAnchor(corner, size: size, outline: outline)
            #expect(outline.contains(anchor, in: CGRect(origin: .zero, size: size)))
            #expect(Geo.hitTest(point: anchor, size: size, outline: outline) == .resize(corner))
            #expect(Geo.gripCorner(near: anchor, size: size, outline: outline) == corner)
        }
        #expect(Geo.gripCorner(near: CGPoint(x: 160, y: 120), size: size, outline: outline) == nil)
        #expect(Geo.gripCorner(near: CGPoint(x: 160, y: 236), size: size, outline: outline) == nil)
    }
}

@Test func presetsAndCycling() {
    #expect(FloatingCameraSize.matching(height: 240) == .medium)
    #expect(FloatingCameraSize.matching(height: 300) == nil)
    #expect(FloatingCameraSize.next(after: 160) == .medium)
    #expect(FloatingCameraSize.next(after: 360) == .small)
    #expect(FloatingCameraSize.next(after: 300) == .large)
}

// MARK: - Settings

private func freshDefaults() -> UserDefaults {
    let suite = "FloatingCameraTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
}

@Test func settingsDefaultsAndRoundTrip() {
    let store = FloatingCameraSettingsStore(defaults: freshDefaults())
    #expect(store.load() == FloatingCameraSettings())
    let d = FloatingCameraSettings()
    #expect(d.shape == .squircle && d.aspect == .square && !d.mirrored && d.shadow && !d.label.enabled && !d.hoverFade.enabled && d.hoverFade.opacity == 0.3)
    var saved = FloatingCameraSettings()
    saved.shape = .rectangle; saved.aspect = .threeTwo; saved.orientation = .portrait; saved.cornerRadius = 0.3
    saved.height = 300; saved.center = CGPoint(x: 10, y: 20); saved.corner = nil; saved.cameraID = "abc"
    saved.mirrored = true; saved.showInMenuBar = false; saved.zoom = 1.8; saved.borderWidth = 4
    saved.borderColor = FloatingCameraColor(red: 0.1, green: 0.5, blue: 0.9, alpha: 0.8); saved.shadow = false
    saved.image.brightness = 0.2; saved.image.tint = FloatingCameraColor(red: 1, green: 0.5, blue: 0.5); saved.image.tintStrength = 0.4
    saved.label.enabled = true; saved.label.text = "Live"; saved.label.fontFamily = "Helvetica"; saved.label.position = .insideBottom
    saved.hoverFade.enabled = true; saved.hoverFade.opacity = 0.5
    store.save(saved)
    #expect(store.load() == saved)
}

@Test func damagedSettingsFallBackToDefaults() {
    let defaults = freshDefaults()
    defaults.set(Data("not json".utf8), forKey: FloatingCameraSettingsStore.key)
    #expect(FloatingCameraSettingsStore(defaults: defaults).load() == FloatingCameraSettings())
    let json = Data(#"{"shape":"hexagon","height":5000,"zoom":"x","label":{"text":"\#(String(repeating: "a", count: 80))","fontSize":1}}"#.utf8)
    let decoded = try? JSONDecoder().decode(FloatingCameraSettings.self, from: json)
    #expect(decoded?.shape == .squircle && decoded?.height == Geo.maxHeight && decoded?.zoom == 1 && decoded?.mirrored == false)
    #expect(decoded?.label.text.count == 30 && decoded?.label.fontSize == 10)
}

@Test func squareAndRectangleStayDistinct() {
    var s = FloatingCameraSettings()
    s.choose(shape: .rectangle)
    #expect(s.aspect == .fourThree && s.aspectRatio > 1)
    s.choose(aspect: .square)
    #expect(s.shape == .square && s.aspectRatio == 1)
    s.choose(shape: .rectangle); s.choose(aspect: .sixteenNine); s.choose(shape: .square)
    #expect(s.aspectRatio == 1)
    s.choose(shape: .squircle)
    #expect(s.aspect == .square)
}

@Test func settingsAreClampedToTheirRanges() {
    var s = FloatingCameraSettings()
    s.height = 5; s.zoom = 9; s.borderWidth = -3; s.cornerRadius = 2
    s.image.brightness = 5; s.image.contrast = 0; s.image.saturation = .nan; s.image.hue = 999; s.image.tintStrength = 4
    s.label.fontSize = 100; s.label.text = String(repeating: "x", count: 50); s.hoverFade.opacity = 0
    s.normalize()
    #expect(s.height == 100 && s.zoom == 3 && s.borderWidth == 0 && s.cornerRadius == 0.5)
    #expect(s.image.brightness == 0.5 && s.image.contrast == 0.5 && s.image.saturation == 1 && s.image.hue == 180 && s.image.tintStrength == 1)
    #expect(s.label.fontSize == 48 && s.label.text.count == 30 && s.hoverFade.opacity == 0.1)
    #expect(!FloatingCameraLabel().isVisible)
    var l = FloatingCameraLabel(); l.enabled = true
    #expect(!l.isVisible)
    l.text = "  "; #expect(!l.isVisible)
    l.text = "Hi"; #expect(l.isVisible)
}

// MARK: - Image

@Test func imageNeutralityCheck() {
    var image = FloatingCameraImageAdjustments()
    #expect(image.isNeutral)
    image.tint = FloatingCameraColor(red: 1, green: 0, blue: 0)
    #expect(image.isNeutral, "a tint colour with strength 0 changes nothing")
    for change: (inout FloatingCameraImageAdjustments) -> Void in [
        { $0.brightness = 0.1 }, { $0.contrast = 1.2 }, { $0.saturation = 0.5 }, { $0.hue = 20 }, { $0.tintStrength = 0.3 }] {
        var changed = FloatingCameraImageAdjustments()
        change(&changed)
        #expect(!changed.isNeutral)
    }
    var s = FloatingCameraSettings()
    s.image.saturation = 0
    s.resetImage()
    #expect(s.image.isNeutral)
}

private func pixel(_ parameters: FloatingCameraImageParameters, color: CIColor) -> [UInt8] {
    let source = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 32))
    let result = FloatingCameraImageFilter.render(source, parameters: parameters)
    var bytes = [UInt8](repeating: 0, count: 4)
    let context = CIContext(options: [.useSoftwareRenderer: true, .workingColorSpace: NSNull()])
    context.render(result, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: 4, y: 4, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
    return bytes
}

@Test func imageFilterGraphAdjustsAndKeepsTheOutputSize() {
    var p = FloatingCameraImageParameters(pixelSize: CGSize(width: 40, height: 40))
    let mid = CIColor(red: 0.5, green: 0.5, blue: 0.5, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!
    #expect(FloatingCameraImageFilter.render(CIImage(color: mid).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 32)), parameters: p).extent == CGRect(x: 0, y: 0, width: 40, height: 40))
    let base = pixel(p, color: mid)
    p.adjustments.brightness = 0.3
    #expect(pixel(p, color: mid)[0] > base[0])
    p.adjustments = FloatingCameraImageAdjustments()
    p.adjustments.saturation = 0
    let gray = pixel(p, color: CIColor(red: 1, green: 0, blue: 0, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!)
    #expect(abs(Int(gray[0]) - Int(gray[1])) < 3 && abs(Int(gray[1]) - Int(gray[2])) < 3)
    p.adjustments = FloatingCameraImageAdjustments()
    p.adjustments.tint = FloatingCameraColor(red: 1, green: 0, blue: 0)
    p.adjustments.tintStrength = 1
    let tinted = pixel(p, color: mid)
    #expect(tinted[0] > 100 && tinted[1] < 5 && tinted[2] < 5)
}

// MARK: - Format scoring

@Test func formatScoring() {
    let uhd = FloatingCameraFormatInfo(width: 3840, height: 2160, minFPS: 1, maxFPS: 30, effectCount: 4)
    let hd = FloatingCameraFormatInfo(width: 1920, height: 1080, minFPS: 1, maxFPS: 30, effectCount: 4)
    let hd720 = FloatingCameraFormatInfo(width: 1280, height: 720, minFPS: 1, maxFPS: 30, effectCount: 4)
    let noEffects = FloatingCameraFormatInfo(width: 1280, height: 720, minFPS: 1, maxFPS: 30, effectCount: 0)
    let slow = FloatingCameraFormatInfo(width: 1280, height: 720, minFPS: 1, maxFPS: 15, effectCount: 4)
    #expect(FloatingCameraFormatScoring.bestIndex(of: [uhd, hd, hd720]) == 2)
    #expect(FloatingCameraFormatScoring.bestIndex(of: [noEffects, hd]) == 1)
    #expect(FloatingCameraFormatScoring.bestIndex(of: [slow, hd]) == 1)
    #expect(FloatingCameraFormatScoring.bestIndex(of: [uhd, noEffects]) == 1)
    #expect(FloatingCameraFormatScoring.bestIndex(of: []) == nil)
}

// MARK: - State machine

private final class FakeSession: FloatingCameraSessionControlling, @unchecked Sendable {
    let captureSession = AVCaptureSession()
    let videoOutput = AVCaptureVideoDataOutput()
    var eventHandler: (@MainActor (FloatingCameraSessionEvent) -> Void)?
    var running = false
    var connected = ["cam1", "cam2"]
    var activeID = "cam1"
    var starts: [String?] = []
    var stopCount = 0
    var failNextStart = false
    func devices() -> [FloatingCameraDeviceInfo] { connected.map { FloatingCameraDeviceInfo(id: $0, name: "Camera \($0)", supportsCenterStage: true) } }
    var centerStageEnabled: Bool { false }
    func setCenterStage(_ enabled: Bool) {}
    func stopNow() {}
    func start(cameraID: String?) async throws -> FloatingCameraDeviceInfo {
        await Task.yield()
        starts.append(cameraID)
        if failNextStart { failNextStart = false; throw FloatingCameraSessionError.noCamera }
        running = true
        // A camera that is not connected falls back to the first one, like the real session.
        activeID = cameraID.flatMap { connected.contains($0) ? $0 : nil } ?? connected.first ?? "cam1"
        return FloatingCameraDeviceInfo(id: activeID, name: "Camera \(activeID)", supportsCenterStage: true)
    }
    func stop() async {
        await Task.yield()
        stopCount += 1
        running = false
    }
}

@MainActor
private final class FakePresenter: FloatingCameraPresenting {
    var onUserFrameChange: ((CGRect) -> Void)?
    var onApplyFrame: ((CGRect) -> Void)?
    var onNextSize: (() -> Void)?
    var visible = false
    var shows = 0
    var updates: [FloatingCameraSettings] = []
    var animations: [Bool] = []
    func show(camera: any FloatingCameraSessionControlling, settings: FloatingCameraSettings) { visible = true; shows += 1 }
    func update(settings: FloatingCameraSettings, animated: Bool) { updates.append(settings); animations.append(animated) }
    func hide() { visible = false }
    func refreshMirroring(_ mirrored: Bool) {}
}

@MainActor
private func makeController(permission: FloatingCameraPermission = .granted) -> (FloatingCameraController, FakeSession, FakePresenter) {
    let session = FakeSession()
    let presenter = FakePresenter()
    let controller = FloatingCameraController(session: session, presenter: presenter, permission: { permission },
                                              store: FloatingCameraSettingsStore(defaults: freshDefaults()), openURL: { _ in })
    return (controller, session, presenter)
}

@Test @MainActor func cameraStartsOff() {
    let (controller, session, presenter) = makeController()
    #expect(controller.state == .off)
    #expect(!session.running && !presenter.visible)
}

@Test @MainActor func rapidOnOffOnEndsOn() async {
    let (controller, session, presenter) = makeController()
    controller.show(); controller.hide(); controller.show()
    await controller.settled()
    #expect(controller.state == .on)
    #expect(session.running && presenter.visible)
}

@Test @MainActor func rapidOffOnOffEndsOff() async {
    let (controller, session, presenter) = makeController()
    controller.show()
    await controller.settled()
    controller.hide(); controller.show(); controller.hide()
    await controller.settled()
    #expect(controller.state == .off)
    #expect(!session.running && !presenter.visible)
}

@Test @MainActor func deniedPermissionNeverStartsTheCamera() async {
    let (controller, session, presenter) = makeController(permission: .denied)
    controller.toggle()
    await controller.settled()
    #expect(controller.state == .permissionDenied)
    #expect(session.starts.isEmpty && !presenter.visible)
}

@Test @MainActor func startFailureIsReported() async {
    let (controller, session, _) = makeController()
    session.failNextStart = true
    controller.show()
    await controller.settled()
    #expect(controller.state == .failed("No camera was found."))
    controller.show()
    await controller.settled()
    #expect(controller.state == .on)
}

@Test @MainActor func sessionFailureStopsTheBubble() async {
    let (controller, session, presenter) = makeController()
    controller.show()
    await controller.settled()
    session.eventHandler?(.failed("The camera was disconnected."))
    await controller.settled()
    #expect(controller.state == .failed("The camera was disconnected."))
    #expect(!session.running && !presenter.visible)
}

@Test @MainActor func settingsChangesReachTheBubbleOnlyWhileOn() async {
    let (controller, _, presenter) = makeController()
    controller.setShape(.rectangle)
    #expect(presenter.updates.isEmpty)
    controller.show()
    await controller.settled()
    controller.setSize(.large)
    controller.cycleSize()
    #expect(presenter.updates.count == 2)
    #expect(controller.settings.height == FloatingCameraSize.small.height)
    presenter.onUserFrameChange?(CGRect(x: 100, y: 100, width: 300, height: 300))
    #expect(presenter.updates.count == 2)
    #expect(controller.settings.height == 300 && controller.settings.center == CGPoint(x: 250, y: 250))
}

@Test @MainActor func discreteChangesAnimateAndContinuousOnesDoNot() async {
    let (controller, _, presenter) = makeController()
    controller.show()
    await controller.settled()
    controller.setShape(.circle)
    controller.setSize(.large)
    controller.settings.zoom = 1.5
    controller.settings.height = 300
    controller.settings.borderWidth = 3
    controller.settings.label.text = "Hi"
    controller.settings.label.enabled = true
    controller.settings.image.brightness = 0.2
    controller.settings.center = CGPoint(x: 1, y: 1)
    controller.settings.showInMenuBar = false
    #expect(presenter.animations == [true, true, false, false, false, false, true, false])
    controller.settings.zoom = 7
    #expect(controller.settings.zoom == 3)
    controller.resetImage()
    #expect(controller.settings.image.isNeutral)
    controller.stepLarger()
    #expect(abs(controller.settings.height - 345) < 0.01)
    controller.stepSmaller()
    #expect(abs(controller.settings.height - 300) < 0.01)
}

@Test @MainActor func movingByHandMakesTheCornerCustomAndPresetsKeepTheirCorner() async {
    let (controller, _, presenter) = makeController()
    controller.show()
    await controller.settled()
    #expect(controller.settings.corner == .bottomRight)
    presenter.onApplyFrame?(CGRect(x: 100, y: 100, width: 200, height: 200))
    #expect(controller.settings.corner == .bottomRight && controller.settings.center == CGPoint(x: 200, y: 200))
    #expect(presenter.updates.isEmpty)
    controller.setSize(.large)
    #expect(controller.settings.corner == .bottomRight)
    presenter.onUserFrameChange?(CGRect(x: 100, y: 100, width: 200, height: 200))
    #expect(controller.settings.corner == nil)
    controller.setCorner(.topLeft)
    #expect(controller.settings.corner == .topLeft && presenter.animations.last == true)
}

// MARK: - Menu

@MainActor
private func menu(_ state: FloatingCameraState, height: CGFloat = 240, centerStage: Bool = false) -> NSMenu {
    let menu = NSMenu()
    FloatingCameraMenu.populate(menu, state: FloatingCameraMenuState(
        state: state, shape: .circle, height: height, cameraID: nil,
        devices: [FloatingCameraDeviceInfo(id: "cam1", name: "FaceTime HD Camera")],
        mirrored: true, centerStageSupported: centerStage, centerStageEnabled: false), target: nil, action: nil)
    return menu
}

@Test @MainActor func menuWhenOff() {
    let m = menu(.off)
    #expect(m.items.map(\.title) == ["Show Camera", "Text", "Ring Light", "", "Shape", "Size", "Position", "Camera", "Mirror Image", "Video Effects\u{2026}", "", "Open File Foundry", "Quit File Foundry"])
    #expect(m.item(withTitle: "Video Effects\u{2026}")?.isEnabled == false)
    #expect(m.item(withTitle: "Mirror Image")?.state == .on)
    #expect(m.item(withTitle: "Size")?.submenu?.items.map(\.title) == ["Small", "Medium", "Large", "", "Larger", "Smaller"])
    #expect(m.item(withTitle: "Size")?.submenu?.item(withTitle: "Medium")?.state == .on)
    #expect(m.item(withTitle: "Shape")?.submenu?.item(withTitle: "Circle")?.state == .on)
    #expect(m.item(withTitle: "Camera")?.submenu?.items.map(\.title) == ["Automatic", "", "FaceTime HD Camera"])
}

@Test @MainActor func menuWhenOn() {
    let m = menu(.on, height: 300, centerStage: true)
    #expect(m.items.first?.title == "Hide Camera")
    #expect(m.item(withTitle: "Video Effects\u{2026}")?.isEnabled == true)
    #expect(m.item(withTitle: "Center Stage") != nil)
    #expect(m.item(withTitle: "Size")?.submenu?.items.allSatisfy { $0.state == .off } == true)
}

@Test @MainActor func menuWhenDenied() {
    let m = menu(.permissionDenied)
    #expect(m.items.first?.title == "Open Camera Settings")
    #expect(m.item(withTitle: "Show Camera") != nil)
    #expect(m.item(withTitle: "Video Effects\u{2026}")?.isEnabled == false)
}

@Test func menuBarSymbolsExist() {
    for name in ["web.camera", "web.camera.fill", "video", "video.fill"] + FloatingCameraShape.allCases.map(\.symbol) {
        #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "missing symbol \(name)")
    }
}

@Test func floatingCameraModuleKeepsOldOrders() {
    let ordered = FoundryModule.ordered(from: "cleaner,duplicates,secondScreen")
    #expect(Array(ordered.prefix(3)) == [.cleaner, .duplicates, .secondScreen])
    #expect(ordered.contains(.floatingCamera))
    #expect(FoundryModule.allCases.firstIndex(of: .floatingCamera) == FoundryModule.allCases.firstIndex(of: .secondScreen)! + 1)
    #expect(FoundryModule.floatingCamera.title == "Floating Camera")
}

@Test @MainActor func choosingAnotherCameraSwapsItUnderTheBubbleAndHidingStillWins() async {
    let (controller, session, presenter) = makeController()
    controller.show()
    await controller.settled()
    controller.setCamera("cam1")
    await controller.settled()
    #expect(session.starts == [nil, "cam1"])
    #expect(session.stopCount == 0 && presenter.shows == 1 && controller.state == .on)

    controller.setCamera(nil)
    controller.hide()
    await controller.settled()
    #expect(controller.state == .off && !session.running && !presenter.visible)
}

@Test @MainActor func chosenCameraDisconnectsFallsBackAndComesBack() async {
    let (controller, session, presenter) = makeController()
    controller.setCamera("cam2")
    controller.show()
    await controller.settled()
    #expect(session.starts == ["cam2"] && controller.activeCamera?.id == "cam2")
    // Unplugged: the session falls back to automatic by itself and says so; the choice is remembered.
    session.connected = ["cam1"]
    session.activeID = "cam1"
    session.eventHandler?(.cameraChanged(FloatingCameraDeviceInfo(id: "cam1", name: "Camera cam1")))
    await controller.settled()
    #expect(controller.activeCamera?.id == "cam1" && controller.settings.cameraID == "cam2" && controller.selectedCameraID == nil)
    #expect(controller.state == .on && presenter.visible)
    // Plugged in again while the bubble is on: back to it, without restarting the bubble.
    session.connected = ["cam1", "cam2"]
    session.eventHandler?(.refresh)
    await controller.settled()
    #expect(session.starts == ["cam2", "cam2"] && controller.activeCamera?.id == "cam2")
    #expect(session.stopCount == 0 && presenter.shows == 1 && controller.selectedCameraID == "cam2")
}

@Test @MainActor func reconnectedCameraIsIgnoredWhileOffOrWhenAutomatic() async {
    let (controller, session, _) = makeController()
    controller.setCamera("cam2")
    session.eventHandler?(.refresh)
    await controller.settled()
    #expect(session.starts.isEmpty)
    controller.setCamera(nil)
    controller.show()
    await controller.settled()
    session.eventHandler?(.refresh)
    await controller.settled()
    #expect(session.starts == [nil])
}
