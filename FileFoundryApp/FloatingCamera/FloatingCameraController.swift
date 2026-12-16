import AVFoundation
import AppKit
import Observation

enum FloatingCameraState: Equatable {
    case off, starting, on
    case failed(String)
    case permissionDenied
}

enum FloatingCameraPermission: Equatable, Sendable {
    case granted, denied
    /// Running without an app bundle (for example `swift run`), where macOS cannot ask for camera access.
    case unavailable
}

@MainActor
@Observable
final class FloatingCameraController {
    static let shared = FloatingCameraController(
        session: FloatingCameraSession(), presenter: FloatingCameraPanelPresenter(),
        permission: FloatingCameraController.systemPermission, store: FloatingCameraSettingsStore())

    private(set) var state: FloatingCameraState = .off
    private(set) var devices: [FloatingCameraDeviceInfo] = []
    private(set) var activeCamera: FloatingCameraDeviceInfo?
    private(set) var centerStageEnabled = false
    /// Every setting the bubble has; the UI can bind to it directly. Values are kept inside their ranges,
    /// saved on every change, and applied to the bubble while it is on.
    var settings: FloatingCameraSettings {
        didSet { settingsChanged(from: oldValue) }
    }

    @ObservationIgnored private let session: any FloatingCameraSessionControlling
    @ObservationIgnored private let presenter: any FloatingCameraPresenting
    @ObservationIgnored private let permission: @MainActor () async -> FloatingCameraPermission
    @ObservationIgnored private let store: FloatingCameraSettingsStore
    @ObservationIgnored private let openURL: @MainActor (URL) -> Void
    @ObservationIgnored private var statusItem: FloatingCameraStatusItem?
    @ObservationIgnored private var desired = false
    @ObservationIgnored private var running = false
    @ObservationIgnored private var cameraChanged = false
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var pendingFailure: String?
    @ObservationIgnored private var applyingPanelFrame = false
    @ObservationIgnored private var animatesNextHeight = false

    init(session: any FloatingCameraSessionControlling, presenter: any FloatingCameraPresenting,
         permission: @escaping @MainActor () async -> FloatingCameraPermission,
         store: FloatingCameraSettingsStore, openURL: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        self.session = session
        self.presenter = presenter
        self.permission = permission
        self.store = store
        self.openURL = openURL
        settings = store.load()
        settings.normalize()
        devices = session.devices()
        centerStageEnabled = session.centerStageEnabled
        session.eventHandler = { [weak self] in self?.handle($0) }
        presenter.onUserFrameChange = { [weak self] in self?.commitFrame($0) }
        presenter.onApplyFrame = { [weak self] in self?.noteAppliedFrame($0) }
        presenter.onNextSize = { [weak self] in self?.cycleSize() }
    }

    // MARK: Derived state

    /// On or about to be on; what the menu and the buttons show.
    var isOn: Bool { state == .on || state == .starting }

    var supportsCenterStage: Bool { isOn && activeCamera?.supportsCenterStage == true }

    /// The chosen camera, or automatic while that camera is not connected.
    var selectedCameraID: String? { devices.contains { $0.id == settings.cameraID } ? settings.cameraID : nil }

    var statusText: String {
        switch state {
        case .off: "Off"
        case .starting: "Starting"
        case .on: activeCamera.map { "On \u{00B7} \($0.name)" } ?? "On"
        case .failed: "Could not start"
        case .permissionDenied: "Camera access is off"
        }
    }

    var menuState: FloatingCameraMenuState {
        FloatingCameraMenuState(state: state, shape: settings.shape, height: settings.height, cameraID: selectedCameraID,
                                devices: devices, mirrored: settings.mirrored,
                                centerStageSupported: supportsCenterStage, centerStageEnabled: centerStageEnabled,
                                aspect: settings.aspect, corner: settings.corner, textOn: settings.label.enabled)
    }

    // MARK: Turning on and off

    func toggle() { request(on: !desired) }
    func show() { request(on: true) }
    func hide() { request(on: false) }

    /// Waits until the last requested state has been reached.
    func settled() async { await worker?.value }

    private func set(_ new: FloatingCameraState) {
        state = new
        statusItem?.update()
    }

    private func request(on: Bool) {
        desired = on
        guard worker == nil else { return }
        worker = Task { [weak self] in
            await self?.drive()
            self?.worker = nil
        }
    }

    /// One loop that moves the real state toward `desired`, so a quick on, off, on ends in the last request.
    private func drive() async {
        while true {
            let want = desired
            if want && !running {
                let wasDenied = state == .permissionDenied
                set(.starting)
                switch await permission() {
                case .denied:
                    desired = false
                    set(.permissionDenied)
                    if wasDenied { openCameraSettings() }
                    continue
                case .unavailable:
                    desired = false
                    set(.failed("Open the File Foundry app to use the camera."))
                    continue
                case .granted: break
                }
                if !desired { set(.off); continue }
                cameraChanged = false
                do {
                    let info = try await session.start(cameraID: settings.cameraID)
                    running = true
                    activeCamera = info
                    if desired {
                        presenter.show(camera: session, settings: settings)
                        set(.on)
                        refreshCenterStage()
                    }
                } catch {
                    desired = false
                    set(.failed((error as? LocalizedError)?.errorDescription ?? "The camera could not start."))
                }
            } else if want && cameraChanged {
                // Another camera was chosen: swap it under the bubble, which stays where it is.
                cameraChanged = false
                do {
                    activeCamera = try await session.start(cameraID: settings.cameraID)
                    presenter.refreshMirroring(settings.mirrored)
                    refreshCenterStage()
                } catch {
                    pendingFailure = (error as? LocalizedError)?.errorDescription ?? "The camera could not start."
                    desired = false
                }
            } else if !want && running {
                presenter.hide()
                await session.stop()
                running = false
                activeCamera = nil
                if let failure = pendingFailure { set(.failed(failure)); pendingFailure = nil } else { set(.off) }
            } else {
                if !want, state == .starting { set(.off) }
                break
            }
        }
    }

    // MARK: Session events

    private func handle(_ event: FloatingCameraSessionEvent) {
        switch event {
        case .refresh:
            devices = session.devices()
            refreshCenterStage()
            returnToChosenCamera()
        case .cameraChanged(let info):
            devices = session.devices()
            activeCamera = info
            presenter.refreshMirroring(settings.mirrored)
            refreshCenterStage()
        case .failed(let message):
            pendingFailure = message
            request(on: false)
        }
    }

    private func refreshCenterStage() { centerStageEnabled = session.centerStageEnabled }

    // MARK: Settings

    private func settingsChanged(from old: FloatingCameraSettings) {
        // Out-of-range values from a slider or a text field are put back inside their ranges (the same value is not re-observed).
        var clean = settings
        clean.normalize()
        if clean != settings { settings = clean }
        store.save(settings)
        statusItem?.update()
        guard state == .on, !applyingPanelFrame else { return }
        // Position, camera and menu bar choices do not change how the bubble looks.
        var visible = settings
        visible.center = old.center; visible.cameraID = old.cameraID; visible.showInMenuBar = old.showInMenuBar
        guard visible != old else { return }
        // Discrete changes ease in 0.2 s; continuous ones (sliders, typing, colours) apply at once.
        let discrete = settings.shape != old.shape || settings.aspect != old.aspect || settings.orientation != old.orientation
            || settings.corner != old.corner || settings.shadow != old.shadow || settings.mirrored != old.mirrored
            || settings.label.enabled != old.label.enabled || settings.label.position != old.label.position
            || settings.hoverFade.enabled != old.hoverFade.enabled || (animatesNextHeight && settings.height != old.height)
        presenter.update(settings: settings, animated: discrete)
    }

    private func withAnimatedHeight(_ change: () -> Void) {
        animatesNextHeight = true
        change()
        animatesNextHeight = false
    }

    func setShape(_ shape: FloatingCameraShape) { settings.choose(shape: shape) }

    func setAspect(_ aspect: FloatingCameraAspect) { settings.choose(aspect: aspect) }

    /// Pins the bubble to a screen corner, 24 pt from the edges; nil keeps it where it is as a custom position.
    func setCorner(_ corner: FloatingCameraCornerPreset?) { settings.corner = corner }

    func setSize(_ size: FloatingCameraSize) { withAnimatedHeight { settings.height = size.height } }

    func cycleSize() { withAnimatedHeight { settings.height = FloatingCameraSize.next(after: settings.height).height } }

    /// About 15 % larger or smaller, for shortcuts.
    func stepLarger() { withAnimatedHeight { settings.height = FloatingCameraGeometry.steppedHeight(settings.height, larger: true) } }
    func stepSmaller() { withAnimatedHeight { settings.height = FloatingCameraGeometry.steppedHeight(settings.height, larger: false) } }

    /// Brightness, contrast, saturation, hue and tint back to neutral; the cheap preview path takes over again.
    func resetImage() { settings.resetImage() }

    /// The chosen camera was unplugged and the bubble fell back to automatic; when it is plugged in again, go back to it.
    private func returnToChosenCamera() {
        guard desired, state == .on, let id = settings.cameraID, activeCamera?.id != id, devices.contains(where: { $0.id == id }) else { return }
        cameraChanged = true
        request(on: true)
    }

    func setCamera(_ id: String?) {
        guard settings.cameraID != id else { return }
        settings.cameraID = id
        guard desired else { return }
        cameraChanged = true
        request(on: true)
    }

    /// The bubble was moved or resized by hand: that is a custom position now.
    private func commitFrame(_ frame: CGRect) {
        applyingPanelFrame = true
        settings.height = frame.height
        settings.center = CGPoint(x: frame.midX, y: frame.midY)
        settings.corner = nil
        applyingPanelFrame = false
    }

    /// The presenter placed the bubble (corner preset, screen change, first show); the corner stays.
    private func noteAppliedFrame(_ frame: CGRect) {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        guard settings.center != center else { return }
        applyingPanelFrame = true
        settings.center = center
        applyingPanelFrame = false
    }

    // MARK: System features

    func setCenterStage(_ enabled: Bool) {
        session.setCenterStage(enabled)
        centerStageEnabled = session.centerStageEnabled
    }

    /// macOS does not let apps turn Portrait, Studio Light or Background on, so this opens the system panel.
    func showVideoEffects() {
        guard isOn else { return }
        AVCaptureDevice.showSystemUserInterface(.videoEffects)
    }

    func openCameraSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") { openURL(url) }
    }

    // MARK: App level

    /// The app was started in the menu bar only: the item stays visible whatever "Show in menu bar" says,
    /// so the app is never left with neither a window nor a menu bar item.
    private(set) var menuBarItemRequired = false

    /// Installs the menu bar item. Called once from the app delegate, never from the command line path or tests.
    func installMenuBarItem(required: Bool = false) {
        if required {
            menuBarItemRequired = true
            settings.showInMenuBar = true
        }
        guard statusItem == nil else { return }
        let item = FloatingCameraStatusItem(controller: self)
        statusItem = item
        item.update()
    }

    /// Stops the camera right away when the app quits, so the camera light goes off.
    func shutdown() {
        desired = false
        presenter.hide()
        session.stopNow()
        running = false
        set(.off)
    }

    private static func systemPermission() async -> FloatingCameraPermission {
        guard Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil else { return .unavailable }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .granted
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video) ? .granted : .denied
        default: return .denied
        }
    }
}
