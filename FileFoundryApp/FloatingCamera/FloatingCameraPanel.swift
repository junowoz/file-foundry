import AVFoundation
import AppKit
import QuartzCore

// The floating bubble: a borderless panel that never takes focus, with one layer-backed view.
// The window is the bubble plus transparent padding for the shadow and the label; every public frame
// (saved, clamped, resized, hit tested) is the BUBBLE's rect, never the window's.
// Neutral image: AVCaptureVideoPreviewLayer reads straight from the camera. Otherwise a CAMetalLayer shows the
// Core Image result from the image pipeline. Nothing here runs per frame on the main thread, and there are no timers.

@MainActor
protocol FloatingCameraPresenting: AnyObject {
    /// The user moved or resized the bubble by hand; the frame is the bubble's.
    var onUserFrameChange: ((CGRect) -> Void)? { get set }
    /// The presenter placed the bubble itself (a corner preset, a screen change); the frame is the bubble's.
    var onApplyFrame: ((CGRect) -> Void)? { get set }
    var onNextSize: (() -> Void)? { get set }
    func show(camera: any FloatingCameraSessionControlling, settings: FloatingCameraSettings)
    func update(settings: FloatingCameraSettings, animated: Bool)
    func hide()
    /// The camera was swapped: mirroring and the processed path need to be set up again.
    func refreshMirroring(_ mirrored: Bool)
}

/// Fonts and sizes for the text label.
@MainActor
enum FloatingCameraLabelStyle {
    static func font(for label: FloatingCameraLabel) -> NSFont {
        let size = label.fontSize
        if let family = label.fontFamily {
            var font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) ?? NSFont.systemFont(ofSize: size)
            if label.bold { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
            return font
        }
        let base = NSFont.systemFont(ofSize: size, weight: label.bold ? .bold : .medium)
        return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    }

    static func padding(for label: FloatingCameraLabel) -> CGSize {
        CGSize(width: max(10, label.fontSize * 0.7), height: max(4, label.fontSize * 0.3))
    }

    /// Natural size of the label's box, at most `maxWidth` wide; `.none` when there is nothing to show.
    static func layout(for label: FloatingCameraLabel, shape: FloatingCameraShape, bubbleHeight: CGFloat, maxWidth: CGFloat) -> FloatingCameraGeometry.Label {
        guard label.isVisible else { return .none }
        let font = font(for: label)
        let text = (label.displayText as NSString).size(withAttributes: [.font: font])
        let pad = padding(for: label)
        let height = ceil(font.ascender - font.descender + font.leading) + pad.height * 2
        let width = min(ceil(text.width) + pad.width * 2, max(60, maxWidth))
        let inset: CGFloat = shape.hasCornerRadius ? 12 : max(14, bubbleHeight * 0.08)
        return FloatingCameraGeometry.Label(size: CGSize(width: width, height: height), position: label.position, insideInset: inset)
    }
}

/// Owns the panel. The panel exists only while the camera is on.
@MainActor
final class FloatingCameraPanelPresenter: FloatingCameraPresenting {
    var onUserFrameChange: ((CGRect) -> Void)?
    var onApplyFrame: ((CGRect) -> Void)?
    var onNextSize: (() -> Void)?
    private var panel: FloatingCameraPanel?
    private var screenObserver: NSObjectProtocol?

    private var visibleFrames: [CGRect] { NSScreen.screens.map(\.visibleFrame) }

    private func labelLayout(_ settings: FloatingCameraSettings, near frame: CGRect?) -> FloatingCameraGeometry.Label {
        let screens = visibleFrames
        let visible = frame.flatMap { FloatingCameraGeometry.bestScreen(for: $0, in: screens) } ?? NSScreen.main?.visibleFrame ?? screens.first
        return FloatingCameraLabelStyle.layout(for: settings.label, shape: settings.shape, bubbleHeight: settings.height,
                                               maxWidth: (visible?.width ?? 1440) - FloatingCameraGeometry.screenMargin * 2)
    }

    func show(camera: any FloatingCameraSessionControlling, settings: FloatingCameraSettings) {
        let frames = visibleFrames
        let label = labelLayout(settings, near: settings.center.map { CGRect(origin: $0, size: .zero) })
        guard let bubble = FloatingCameraGeometry.placement(for: settings, label: label, current: nil, visibleFrames: frames,
                                                            mainVisible: NSScreen.main?.visibleFrame) else { return }
        let panel = FloatingCameraPanel(bubble: bubble, label: label, camera: camera, settings: settings)
        panel.onUserFrameChange = { [weak self] in self?.onUserFrameChange?($0) }
        panel.onNextSize = { [weak self] in self?.onNextSize?() }
        self.panel = panel
        // macOS mirrors a front camera by itself until it is told otherwise, so always set it.
        panel.cameraView.cameraChanged()
        panel.orderFrontRegardless()
        panel.startPointerTracking()
        onApplyFrame?(bubble)
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reclamp() }
        }
    }

    func update(settings: FloatingCameraSettings, animated: Bool) {
        guard let panel else { return }
        let current = panel.bubbleFrame
        let label = labelLayout(settings, near: current)
        guard let bubble = FloatingCameraGeometry.placement(for: settings, label: label, current: current, visibleFrames: visibleFrames,
                                                            mainVisible: NSScreen.main?.visibleFrame) else { return }
        panel.apply(settings: settings, label: label, bubble: bubble, animated: animated)
        if bubble != current { onApplyFrame?(bubble) }
    }

    func refreshMirroring(_ mirrored: Bool) { panel?.cameraView.cameraChanged() }

    func hide() {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        panel?.stopPointerTracking()
        panel?.cameraView.shutdown()
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }

    /// A saved or current display can disappear; keep the bubble reachable.
    private func reclamp() {
        guard let panel else { return }
        let settings = panel.settings
        let current = panel.bubbleFrame
        let label = labelLayout(settings, near: current)
        let frame = FloatingCameraGeometry.placement(for: settings, label: label, current: current, visibleFrames: visibleFrames,
                                                     mainVisible: NSScreen.main?.visibleFrame) ?? current
        if frame != current || label != panel.labelLayout {
            panel.apply(settings: settings, label: label, bubble: frame, animated: false)
            onApplyFrame?(frame)
        }
    }
}

final class FloatingCameraPanel: NSPanel {
    let cameraView: FloatingCameraView
    private(set) var settings: FloatingCameraSettings
    private(set) var labelLayout: FloatingCameraGeometry.Label
    var onUserFrameChange: ((CGRect) -> Void)?
    var onNextSize: (() -> Void)?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var flagsLocalMonitor: Any?
    private var flagsGlobalMonitor: Any?
    private var fadeGate = FloatingCameraFadeGate()
    private var fadeCheck: DispatchWorkItem?

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// The bubble's rect on screen, without the padding around it.
    var bubbleFrame: CGRect { FloatingCameraGeometry.bubbleFrame(inWindow: frame, label: labelLayout) }

    @MainActor init(bubble: CGRect, label: FloatingCameraGeometry.Label, camera: any FloatingCameraSessionControlling, settings: FloatingCameraSettings) {
        cameraView = FloatingCameraView(camera: camera)
        self.settings = settings
        labelLayout = label
        super.init(contentRect: FloatingCameraGeometry.windowFrame(bubble: bubble, label: label),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        // The shadow is drawn by the view from the bubble's own path; the system's follows the mask poorly.
        hasShadow = false
        level = .statusBar
        hidesOnDeactivate = false
        isMovable = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        // sharingType stays at its default so screen recorders capture the bubble.
        contentView = cameraView
        cameraView.panel = self
        cameraView.menu = FloatingCameraMenuController.shared.menu
        cameraView.configure(settings: settings, label: label, insets: FloatingCameraGeometry.windowInsets(label: label), animated: false)
    }

    override func animationResizeTime(_ newFrame: NSRect) -> TimeInterval { 0.2 }

    /// Applies new settings. Ease-out under 250 ms when `animated`; Reduce Motion makes it instant.
    /// The window's frame animates only while its padding stays the same, so the bubble moves exactly with it.
    @MainActor func apply(settings new: FloatingCameraSettings, label: FloatingCameraGeometry.Label, bubble: CGRect, animated: Bool) {
        let oldInsets = FloatingCameraGeometry.windowInsets(label: labelLayout)
        let newInsets = FloatingCameraGeometry.windowInsets(label: label)
        let animate = animated && oldInsets == newInsets && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        settings = new
        labelLayout = label
        cameraView.configure(settings: new, label: label, insets: newInsets, animated: animated)
        let target = FloatingCameraGeometry.windowFrame(bubble: bubble, label: label)
        if animate, target != frame {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                context.allowsImplicitAnimation = true
                animator().setFrame(target, display: true)
            }
        } else if target != frame {
            setFrame(target, display: true)
        } else {
            cameraView.needsLayout = true
        }
        pointerMoved()
    }

    @MainActor func setBubbleFrame(_ bubble: CGRect, animated: Bool) {
        apply(settings: settings, label: labelLayout, bubble: bubble, animated: animated)
    }

    // MARK: Click-through and hover
    //
    // Global + local mouse-moved monitors switch `ignoresMouseEvents`. The window server's transparent-pixel
    // click-through is not documented for GPU-composited layers, and a hit-test of nil only affects this app.
    // The monitors do a point-in-shape test and nothing else, and exist only while the bubble is visible.
    // Command is read from `NSEvent.modifierFlags` on every move, which needs no permission; the flagsChanged
    // monitors only make it react sooner (the global one fires only where macOS allows it).

    @MainActor func startPointerTracking() {
        let handler: (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved], handler: handler)
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { event in handler(event); return event }
        flagsGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged], handler: handler)
        flagsLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged]) { event in handler(event); return event }
        pointerMoved()
    }

    @MainActor func stopPointerTracking() {
        for monitor in [globalMonitor, localMonitor, flagsGlobalMonitor, flagsLocalMonitor] { if let monitor { NSEvent.removeMonitor(monitor) } }
        fadeCheck?.cancel(); fadeCheck = nil
        globalMonitor = nil; localMonitor = nil; flagsGlobalMonitor = nil; flagsLocalMonitor = nil
    }

    @MainActor func pointerMoved() {
        let over = hit(atScreenPoint: NSEvent.mouseLocation) != .outside
        let held = NSEvent.modifierFlags.contains(.command) || cameraView.isDragging
        let wait = fadeGate.update(enabled: settings.hoverFade.enabled, over: over, held: held, now: ProcessInfo.processInfo.systemUptime)
        fadeCheck?.cancel()
        fadeCheck = nil
        // A resting pointer sends no events, so look again when the wait is over.
        if let wait {
            let check = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.pointerMoved() } }
            fadeCheck = check
            DispatchQueue.main.asyncAfter(deadline: .now() + wait + 0.02, execute: check)
        }
        let fading = fadeGate.isFaded
        ignoresMouseEvents = !over || fading
        let mouse = NSEvent.mouseLocation
        cameraView.updateGrip(at: fading ? nil : CGPoint(x: mouse.x - frame.minX, y: mouse.y - frame.minY))
        cameraView.setFade(fading ? settings.hoverFade.opacity : 1)
    }

    @MainActor func hit(atScreenPoint point: CGPoint) -> FloatingCameraGeometry.Hit {
        guard frame.contains(point) else { return .outside }
        return cameraView.hit(atViewPoint: CGPoint(x: point.x - frame.minX, y: point.y - frame.minY))
    }
}

final class FloatingCameraView: NSView {
    weak var panel: FloatingCameraPanel?

    private let camera: any FloatingCameraSessionControlling
    private let pipeline: FloatingCameraImagePipeline?
    private let previewLayer: AVCaptureVideoPreviewLayer
    private let shadowLayer = CAShapeLayer()
    private let bubbleLayer = CALayer()
    private let maskLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let gripLayer = CAShapeLayer()
    private let labelLayer = CALayer()
    private let textLayer = CATextLayer()

    private var settings = FloatingCameraSettings()
    private var label = FloatingCameraGeometry.Label.none
    private var insets = FloatingCameraGeometry.Insets(left: 0, right: 0, top: 0, bottom: 0)
    private var processing = false
    private var trackingArea: NSTrackingArea?
    private var gripCorner: FloatingCameraGeometry.Corner?
    private var gripVisible = false
    private var fade: CGFloat = 1

    private enum Drag {
        case move(startMouse: CGPoint, startOrigin: CGPoint)
        case resize(FloatingCameraGeometry.Corner)
    }
    private var drag: Drag?
    private var dragged = false
    var isDragging: Bool { drag != nil }

    init(camera: any FloatingCameraSessionControlling) {
        self.camera = camera
        previewLayer = AVCaptureVideoPreviewLayer(session: camera.captureSession)
        pipeline = FloatingCameraImagePipeline(output: camera.videoOutput)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = nil
        previewLayer.videoGravity = .resizeAspectFill

        shadowLayer.fillColor = NSColor.black.cgColor
        shadowLayer.shadowColor = NSColor.black.cgColor
        shadowLayer.shadowOpacity = 0.4
        shadowLayer.shadowRadius = 14
        shadowLayer.shadowOffset = CGSize(width: 0, height: -6)
        layer?.addSublayer(shadowLayer)

        bubbleLayer.backgroundColor = NSColor.black.cgColor
        bubbleLayer.mask = maskLayer
        bubbleLayer.addSublayer(previewLayer)
        if let pipeline {
            pipeline.layer.isHidden = true
            bubbleLayer.addSublayer(pipeline.layer)
        }
        borderLayer.fillColor = nil
        borderLayer.lineJoin = .round
        bubbleLayer.addSublayer(borderLayer)
        layer?.addSublayer(bubbleLayer)

        gripLayer.fillColor = nil
        gripLayer.strokeColor = NSColor.white.withAlphaComponent(0.9).cgColor
        gripLayer.lineWidth = 2
        gripLayer.lineCap = .round
        gripLayer.shadowColor = NSColor.black.cgColor
        gripLayer.shadowOpacity = 0.5
        gripLayer.shadowRadius = 2
        gripLayer.shadowOffset = .zero
        gripLayer.opacity = 0
        layer?.addSublayer(gripLayer)

        textLayer.alignmentMode = .center
        textLayer.truncationMode = .end
        textLayer.isWrapped = false
        labelLayer.addSublayer(textLayer)
        labelLayer.isHidden = true
        layer?.addSublayer(labelLayer)

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Floating camera")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Geometry

    /// The bubble inside this view.
    private var bubbleRect: CGRect {
        CGRect(x: insets.left, y: insets.bottom, width: max(0, bounds.width - insets.left - insets.right),
               height: max(0, bounds.height - insets.top - insets.bottom))
    }

    func hit(atViewPoint point: CGPoint) -> FloatingCameraGeometry.Hit {
        let rect = bubbleRect
        if rect.contains(point) {
            let hit = FloatingCameraGeometry.hitTest(point: CGPoint(x: point.x - rect.minX, y: point.y - rect.minY), size: rect.size, outline: settings.outline)
            if hit != .outside { return hit }
        }
        if !label.isEmpty, FloatingCameraGeometry.labelFrame(bubble: rect, label: label).contains(point) { return .inside }
        return .outside
    }

    // MARK: Settings

    /// Cheap enough to call for every slider tick: it sets layer properties and asks for one layout.
    /// Continuous changes pass `animated: false`; discrete ones fade or move in 0.2 s, ease-out.
    func configure(settings new: FloatingCameraSettings, label newLabel: FloatingCameraGeometry.Label,
                   insets newInsets: FloatingCameraGeometry.Insets, animated: Bool) {
        let old = settings
        let animate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        settings = new
        label = newLabel
        insets = newInsets
        CATransaction.begin()
        if animate {
            CATransaction.setAnimationDuration(0.2)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        shadowLayer.opacity = new.shadow ? 1 : 0
        borderLayer.strokeColor = new.borderColor.cgColor
        borderLayer.isHidden = new.borderWidth < 0.05
        configureLabel(new.label)
        CATransaction.commit()
        if new.mirrored != old.mirrored { applyMirroring() }
        setProcessing(!new.image.isNeutral && pipeline != nil)
        needsLayout = true
    }

    private func configureLabel(_ settings: FloatingCameraLabel) {
        let visible = !label.isEmpty
        labelLayer.isHidden = !visible
        guard visible else { return }
        let font = FloatingCameraLabelStyle.font(for: settings)
        textLayer.font = font
        textLayer.fontSize = font.pointSize
        textLayer.foregroundColor = settings.textColor.cgColor
        textLayer.string = settings.displayText
        labelLayer.backgroundColor = settings.backgroundColor.cgColor
    }

    /// Called after the camera was swapped under the bubble.
    func cameraChanged() {
        applyMirroring()
        if processing { pipeline?.setActive(true) }
    }

    func shutdown() {
        pipeline?.setActive(false)
    }

    private func applyMirroring() {
        guard let connection = previewLayer.connection else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        if connection.isVideoMirroringSupported { connection.isVideoMirrored = settings.mirrored }
        pushPipelineParameters()
    }

    /// Switches between the preview layer and the processed layer. The preview layer keeps running underneath,
    /// so neither direction flashes or restarts the camera.
    private func setProcessing(_ on: Bool) {
        if on != processing, let pipeline {
            processing = on
            if on {
                pushPipelineParameters()
                pipeline.setActive(true)
                pipeline.layer.isHidden = false
            } else {
                pipeline.layer.isHidden = true
                pipeline.layer.contents = nil
                pipeline.setActive(false)
            }
        }
        if processing { pushPipelineParameters() }
    }

    private func pushPipelineParameters() {
        guard let pipeline else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let size = bubbleRect.size
        pipeline.update(FloatingCameraImageParameters(
            adjustments: settings.image, zoom: settings.zoom, mirrored: settings.mirrored,
            pixelSize: CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())))
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        // Implicit animations off, so the layers never lag behind the window during a live drag.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let rect = bubbleRect
        let local = CGRect(origin: .zero, size: rect.size)
        let path = settings.outline.path(in: local)
        shadowLayer.frame = rect
        shadowLayer.path = path
        shadowLayer.shadowPath = path
        bubbleLayer.frame = rect
        maskLayer.frame = local
        maskLayer.path = path
        let zoom = settings.zoom
        previewLayer.frame = local.insetBy(dx: -local.width * (zoom - 1) / 2, dy: -local.height * (zoom - 1) / 2)
        if let pipeline {
            let scale = window?.backingScaleFactor ?? 2
            pipeline.layer.frame = local
            pipeline.layer.contentsScale = scale
            pipeline.layer.drawableSize = CGSize(width: max(1, (local.width * scale).rounded()), height: max(1, (local.height * scale).rounded()))
        }
        // Drawn inside the shape along the same path; the mask clips the outer half of the stroke.
        borderLayer.frame = local
        borderLayer.path = path
        borderLayer.lineWidth = settings.borderWidth * 2
        gripLayer.frame = bounds
        gripLayer.path = gripPath(in: rect)
        layoutLabel(bubble: rect)
        pushPipelineParameters()
        CATransaction.commit()
    }

    private func layoutLabel(bubble: CGRect) {
        guard !label.isEmpty else { return }
        let frame = FloatingCameraGeometry.labelFrame(bubble: bubble, label: label)
        let pad = FloatingCameraLabelStyle.padding(for: settings.label)
        let font = FloatingCameraLabelStyle.font(for: settings.label)
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        labelLayer.frame = frame
        labelLayer.cornerRadius = frame.height / 2
        labelLayer.contentsScale = window?.backingScaleFactor ?? 2
        textLayer.contentsScale = labelLayer.contentsScale
        textLayer.frame = CGRect(x: pad.width, y: (frame.height - lineHeight) / 2, width: max(0, frame.width - pad.width * 2), height: lineHeight)
    }

    /// Two short diagonal strokes in the corner the pointer is close to.
    private func gripPath(in rect: CGRect) -> CGPath? {
        guard let gripCorner else { return nil }
        let anchor = FloatingCameraGeometry.gripAnchor(gripCorner, size: rect.size, outline: settings.outline)
        let sign = FloatingCameraGeometry.direction(of: gripCorner)
        let x = rect.minX + anchor.x, y = rect.minY + anchor.y
        let path = CGMutablePath()
        for length: CGFloat in [10, 5] {
            path.move(to: CGPoint(x: x, y: y - sign.y * length))
            path.addLine(to: CGPoint(x: x - sign.x * length, y: y))
        }
        return path
    }

    // MARK: Hover

    /// Shows the grip of the corner under the pointer and hides it everywhere else. `point` is nil for no grip.
    func updateGrip(at point: CGPoint?) {
        let rect = bubbleRect
        var corner = point.flatMap {
            FloatingCameraGeometry.gripCorner(near: CGPoint(x: $0.x - rect.minX, y: $0.y - rect.minY), size: rect.size, outline: settings.outline)
        }
        // While resizing, the pointer can run past the size limits; the grip stays.
        if case .resize(let dragged) = drag { corner = dragged }
        if let corner, corner != gripCorner {
            gripCorner = corner
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            gripLayer.path = gripPath(in: rect)
            CATransaction.commit()
        }
        guard (corner != nil) != gripVisible else { return }
        gripVisible = corner != nil
        animateOpacity { gripLayer.opacity = gripVisible ? 1 : 0 }
    }

    /// Fades the whole bubble and label for hover fade; 1 is fully visible.
    func setFade(_ opacity: CGFloat) {
        guard opacity != fade else { return }
        fade = opacity
        animateOpacity { layer?.opacity = Float(opacity) }
    }

    private func animateOpacity(_ change: () -> Void) {
        CATransaction.begin()
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { CATransaction.setDisableActions(true) } else { CATransaction.setAnimationDuration(0.12) }
        change()
        CATransaction.commit()
    }

    // MARK: Tracking and cursor

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) { updateCursor(at: event.locationInWindow) }
    override func cursorUpdate(with event: NSEvent) { updateCursor(at: event.locationInWindow) }

    private func updateCursor(at point: CGPoint) {
        switch hit(atViewPoint: point) {
        case .resize(let corner): Self.cursor(for: corner).set()
        default: NSCursor.arrow.set()
        }
    }

    private static func cursor(for corner: FloatingCameraGeometry.Corner) -> NSCursor {
        let northWestSouthEast = corner == .topLeft || corner == .bottomRight
        if #available(macOS 15.0, *) {
            return NSCursor.frameResize(position: corner.position, directions: [.inward, .outward])
        }
        return fallbackCursor(northWestSouthEast: northWestSouthEast)
    }

    /// macOS 14 has no public diagonal resize cursor, so draw one from a system symbol.
    private static func fallbackCursor(northWestSouthEast: Bool) -> NSCursor {
        let side: CGFloat = 18
        guard let symbol = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: nil) else { return .crosshair }
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            if !northWestSouthEast {
                let flip = NSAffineTransform()
                flip.translateX(by: rect.width, yBy: 0)
                flip.scaleX(by: -1, yBy: 1)
                flip.concat()
            }
            // White outline under a black symbol, so the cursor reads on any video.
            for (color, inset) in [(NSColor.white, 0.0), (NSColor.black, 2.0)] {
                let tinted = symbol.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [color])) ?? symbol
                tinted.draw(in: rect.insetBy(dx: inset, dy: inset))
            }
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: side / 2, y: side / 2))
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        guard let panel else { return }
        dragged = false
        let location = NSEvent.mouseLocation
        switch hit(atViewPoint: convert(event.locationInWindow, from: nil)) {
        case .outside:
            drag = nil
        case .resize(let corner):
            drag = .resize(corner)
        case .inside:
            if event.clickCount == 2 { drag = nil; panel.onNextSize?(); return }
            drag = .move(startMouse: location, startOrigin: panel.bubbleFrame.origin)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let panel, let drag else { return }
        dragged = true
        let location = NSEvent.mouseLocation
        let screens = NSScreen.screens.map(\.visibleFrame)
        var bubble = panel.bubbleFrame
        switch drag {
        case .move(let startMouse, let startOrigin):
            bubble.origin = CGPoint(x: startOrigin.x + location.x - startMouse.x, y: startOrigin.y + location.y - startMouse.y)
        case .resize(let corner):
            bubble = FloatingCameraGeometry.resize(frame: bubble, ratio: settings.aspectRatio, corner: corner, pointer: location, visibleFrames: screens)
        }
        panel.setBubbleFrame(bubble, animated: false)
        NSCursor.current.set()
    }

    override func mouseUp(with event: NSEvent) {
        guard let panel, drag != nil else { return }
        panel.pointerMoved()
        drag = nil
        panel.pointerMoved()
        // A plain click must not turn a corner position into a custom one.
        guard dragged else { return }
        let current = panel.bubbleFrame
        let frame = FloatingCameraGeometry.clamp(current, label: label, to: NSScreen.screens.map(\.visibleFrame))
        if frame != current { panel.setBubbleFrame(frame, animated: true) }
        panel.onUserFrameChange?(frame)
    }

    /// Pinch resizes around the centre.
    override func magnify(with event: NSEvent) {
        guard let panel else { return }
        let current = panel.bubbleFrame
        let ratio = settings.aspectRatio
        let height = FloatingCameraGeometry.clampedHeight(current.height * (1 + event.magnification), ratio: ratio, label: label)
        let frame = FloatingCameraGeometry.frame(ratio: ratio, height: height, center: CGPoint(x: current.midX, y: current.midY), label: label,
                                                 visibleFrames: NSScreen.screens.map(\.visibleFrame))
        panel.setBubbleFrame(frame, animated: false)
        if event.phase == .ended || event.phase == .cancelled {
            panel.onUserFrameChange?(frame)
        }
    }
}

private extension FloatingCameraGeometry.Corner {
    @available(macOS 15.0, *)
    var position: NSCursor.FrameResizePosition {
        switch self {
        case .topLeft: .topLeft
        case .topRight: .topRight
        case .bottomLeft: .bottomLeft
        case .bottomRight: .bottomRight
        }
    }
}
