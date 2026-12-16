@preconcurrency import AVFoundation
import AppKit
import Foundation

// The camera side of the floating bubble: video input only, no outputs, no recording, no microphone.
// The preview layer reads straight from the capture session; File Foundry never touches the frames.

struct FloatingCameraDeviceInfo: Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var supportsCenterStage = false
}

enum FloatingCameraSessionEvent: Sendable, Equatable {
    /// The list of cameras, the system's preferred camera or the Center Stage state changed.
    case refresh
    /// The camera in use changed (for example an unplugged camera fell back to automatic).
    case cameraChanged(FloatingCameraDeviceInfo)
    /// The camera cannot be used any more; the session is stopped.
    case failed(String)
}

enum FloatingCameraSessionError: LocalizedError, Equatable {
    case noCamera, cannotUse(String)
    var errorDescription: String? {
        switch self {
        case .noCamera: "No camera was found."
        case .cannotUse(let reason): reason
        }
    }
}

/// What the controller needs from the camera. The real one owns an AVCaptureSession; tests use a fake.
protocol FloatingCameraSessionControlling: AnyObject, Sendable {
    var captureSession: AVCaptureSession { get }
    /// Frames for the processed path; attached whenever the camera starts, idle until the image pipeline takes it.
    var videoOutput: AVCaptureVideoDataOutput { get }
    var eventHandler: (@MainActor (FloatingCameraSessionEvent) -> Void)? { get set }
    func devices() -> [FloatingCameraDeviceInfo]
    func start(cameraID: String?) async throws -> FloatingCameraDeviceInfo
    func stop() async
    /// Synchronous stop for app termination.
    func stopNow()
    var centerStageEnabled: Bool { get }
    func setCenterStage(_ enabled: Bool)
}

/// A camera format reduced to the numbers that matter for choosing one.
struct FloatingCameraFormatInfo: Equatable, Sendable {
    var width: Int
    var height: Int
    var minFPS: Double
    var maxFPS: Double
    /// How many of Portrait, Center Stage, Studio Light and Background Replacement this format supports.
    var effectCount: Int

    var supports30FPS: Bool { minFPS <= 30.01 && maxFPS >= 29.99 }
}

enum FloatingCameraFormatScoring {
    /// Higher is better. Formats that support the system video effects win, then 30 fps, then a size of
    /// about 720p to 1080p. Anything above 1080p scores low so the camera stays light.
    static func score(_ format: FloatingCameraFormatInfo) -> Double {
        var score = Double(format.effectCount) * 1000
        if format.supports30FPS { score += 400 }
        if format.height > 1080 {
            score -= 10_000 + Double(format.height - 1080) / 10
        } else if format.height >= 720 {
            score += 300 - Double(format.height - 720) / 10
        } else {
            score += 300 - Double(720 - format.height) * 2
        }
        return score
    }

    static func bestIndex(of formats: [FloatingCameraFormatInfo]) -> Int? {
        formats.indices.max { score(formats[$0]) < score(formats[$1]) }
    }
}

/// Runs the AVCaptureSession on its own serial queue; nothing here blocks the main thread.
final class FloatingCameraSession: NSObject, FloatingCameraSessionControlling, @unchecked Sendable {
    // All mutable state below is touched only on `queue`, except `eventHandler` (main actor).
    let captureSession = AVCaptureSession()
    let videoOutput = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "com.junowoz.filefoundry.floating-camera")
    private var pinnedCameraID: String?
    private var wantsRunning = false
    private var restartsLeft = 1
    private var observers: [NSObjectProtocol] = []

    nonisolated(unsafe) var eventHandler: (@MainActor (FloatingCameraSessionEvent) -> Void)?

    override init() {
        super.init()
        installObservers()
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) }
        for key in Self.observedClassKeys { AVCaptureDevice.removeObserver(self, forKeyPath: key) }
    }

    // MARK: Devices

    private static func discovery() -> AVCaptureDevice.DiscoverySession {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera],
            mediaType: .video, position: .unspecified)
    }

    private static func info(_ device: AVCaptureDevice) -> FloatingCameraDeviceInfo {
        FloatingCameraDeviceInfo(id: device.uniqueID, name: device.localizedName,
                                 supportsCenterStage: device.formats.contains { $0.isCenterStageSupported })
    }

    func devices() -> [FloatingCameraDeviceInfo] {
        Self.discovery().devices.map(Self.info)
    }

    /// Automatic is the camera chosen in the system's video effects or Continuity Camera settings,
    /// then the system's pick, then the default.
    private static func automaticDevice() -> AVCaptureDevice? {
        AVCaptureDevice.userPreferredCamera ?? AVCaptureDevice.systemPreferredCamera ?? AVCaptureDevice.default(for: .video)
    }

    private static func device(for id: String?) -> AVCaptureDevice? {
        if let id, let match = discovery().devices.first(where: { $0.uniqueID == id }) { return match }
        return automaticDevice()
    }

    // MARK: Formats

    private static func formatInfo(_ format: AVCaptureDevice.Format) -> FloatingCameraFormatInfo {
        let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        var effects = 0
        if format.isPortraitEffectSupported { effects += 1 }
        if format.isCenterStageSupported { effects += 1 }
        if format.isStudioLightSupported { effects += 1 }
        if #available(macOS 15.0, *), format.isBackgroundReplacementSupported { effects += 1 }
        let ranges = format.videoSupportedFrameRateRanges
        return FloatingCameraFormatInfo(
            width: Int(dimensions.width), height: Int(dimensions.height),
            minFPS: ranges.map(\.minFrameRate).min() ?? 0, maxFPS: ranges.map(\.maxFrameRate).max() ?? 0,
            effectCount: effects)
    }

    /// Call with the device locked for configuration.
    private static func configureFormat(of device: AVCaptureDevice) {
        guard let index = FloatingCameraFormatScoring.bestIndex(of: device.formats.map(formatInfo)) else { return }
        let format = device.formats[index]
        device.activeFormat = format
        if formatInfo(format).supports30FPS {
            device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
            device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
        }
    }

    // MARK: Start and stop

    func start(cameraID: String?) async throws -> FloatingCameraDeviceInfo {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                self.pinnedCameraID = cameraID
                self.restartsLeft = 1
                do { continuation.resume(returning: try self.configureAndRun(cameraID: cameraID)) } catch { continuation.resume(throwing: error) }
            }
        }
    }

    func stop() async {
        await withCheckedContinuation { continuation in
            queue.async { self.tearDown(); continuation.resume() }
        }
    }

    func stopNow() { queue.sync { tearDown() } }

    /// Queue only.
    private func configureAndRun(cameraID: String?) throws -> FloatingCameraDeviceInfo {
        guard let device = Self.device(for: cameraID) else { throw FloatingCameraSessionError.noCamera }
        let input: AVCaptureDeviceInput
        do { input = try AVCaptureDeviceInput(device: device) } catch {
            throw FloatingCameraSessionError.cannotUse("The camera could not be opened.")
        }
        captureSession.beginConfiguration()
        captureSession.inputs.forEach { captureSession.removeInput($0) }
        guard captureSession.canAddInput(input) else {
            captureSession.commitConfiguration()
            throw FloatingCameraSessionError.cannotUse("The camera could not be used.")
        }
        captureSession.addInput(input)
        // The output joins before the session starts, so switching to the processed path later never reconfigures a running session.
        if !captureSession.outputs.contains(videoOutput), captureSession.canAddOutput(videoOutput) { captureSession.addOutput(videoOutput) }
        captureSession.commitConfiguration()
        videoOutput.connection(with: .video)?.isEnabled = videoOutput.sampleBufferDelegate != nil
        wantsRunning = true
        // On macOS the session replaces the chosen format when it starts, unless the device stays locked until then.
        let locked = (try? device.lockForConfiguration()) != nil
        if locked { Self.configureFormat(of: device) }
        captureSession.startRunning()
        if locked { device.unlockForConfiguration() }
        return Self.info(device)
    }

    /// Queue only. Removing the input is what turns the camera light off.
    private func tearDown() {
        wantsRunning = false
        if captureSession.isRunning { captureSession.stopRunning() }
        captureSession.beginConfiguration()
        captureSession.inputs.forEach { captureSession.removeInput($0) }
        captureSession.commitConfiguration()
    }

    // MARK: Center Stage

    var centerStageEnabled: Bool { AVCaptureDevice.isCenterStageEnabled }

    func setCenterStage(_ enabled: Bool) {
        // Cooperative: the app and Control Center both control it, and the last change wins.
        AVCaptureDevice.centerStageControlMode = .cooperative
        AVCaptureDevice.isCenterStageEnabled = enabled
    }

    // MARK: Notifications

    private static let observedClassKeys = ["userPreferredCamera", "systemPreferredCamera", "centerStageEnabled"]

    private func installObservers() {
        let center = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: AVCaptureDevice.wasConnectedNotification, object: nil, queue: nil) { [weak self] _ in
            self?.emit(.refresh)
        })
        observers.append(center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: nil) { [weak self] note in
            guard let self, let device = note.object as? AVCaptureDevice else { return }
            self.deviceDisconnected(id: device.uniqueID)
        })
        observers.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: captureSession, queue: nil) { [weak self] _ in
            self?.runtimeError()
        })
        // An interruption (another app taking the camera, a Continuity Camera dropping out) needs no work:
        // the session resumes by itself when the camera comes back.
        observers.append(workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.queue.async { if self.captureSession.isRunning { self.captureSession.stopRunning() } }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.queue.async { self.resumeAfterWake() }
        })
        for key in Self.observedClassKeys {
            AVCaptureDevice.addObserver(self, forKeyPath: key, options: [], context: nil)
        }
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        emit(.refresh)
    }

    private func emit(_ event: FloatingCameraSessionEvent) {
        Task { @MainActor [weak self] in self?.eventHandler?(event) }
    }

    private func deviceDisconnected(id: String) {
        queue.async {
            let current = self.captureSession.inputs.compactMap { ($0 as? AVCaptureDeviceInput)?.device }.first
            guard self.wantsRunning, current?.uniqueID == id else { self.emit(.refresh); return }
            // The camera in use is gone: fall back to automatic, or give up when there is none. The chosen camera stays
            // remembered, and the controller switches back to it when it reconnects.
            do { self.emit(.cameraChanged(try self.configureAndRun(cameraID: nil))) } catch {
                self.tearDown()
                self.emit(.failed("The camera was disconnected."))
            }
        }
    }

    private func runtimeError() {
        queue.async {
            guard self.wantsRunning else { return }
            if self.restartsLeft > 0 {
                self.restartsLeft -= 1
                do { self.emit(.cameraChanged(try self.configureAndRun(cameraID: self.pinnedCameraID))); return } catch {}
            }
            self.tearDown()
            self.emit(.failed("The camera stopped working."))
        }
    }

    private func resumeAfterWake() {
        guard wantsRunning, !captureSession.isRunning else { return }
        if captureSession.inputs.isEmpty || Self.device(for: pinnedCameraID) == nil {
            do { emit(.cameraChanged(try configureAndRun(cameraID: pinnedCameraID))) } catch {
                tearDown()
                emit(.failed("The camera is not available."))
            }
        } else {
            captureSession.startRunning()
        }
    }
}
