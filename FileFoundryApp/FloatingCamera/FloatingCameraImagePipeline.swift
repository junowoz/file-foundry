@preconcurrency import AVFoundation
import CoreImage
import Metal
import QuartzCore
import os

// The processed path of the bubble. Only used while the image is not neutral: camera frames come from the
// session's video data output, go through Core Image on a Metal context and land in a CAMetalLayer, all on one
// background queue. The main thread only sets parameters.

struct FloatingCameraImageParameters: Equatable, Sendable {
    var adjustments = FloatingCameraImageAdjustments()
    var zoom: CGFloat = 1
    var mirrored = false
    /// Size of the drawable in pixels.
    var pixelSize = CGSize.zero
}

/// The Core Image graph, kept apart from Metal so it can be tested with a software context.
enum FloatingCameraImageFilter {
    /// The camera frame mirrored, scaled to fill `pixelSize`, cropped around the centre for the zoom, then adjusted.
    /// The result's extent is exactly `(0, 0, pixelSize)`.
    static func render(_ source: CIImage, parameters p: FloatingCameraImageParameters) -> CIImage {
        let target = CGRect(origin: .zero, size: p.pixelSize)
        let extent = source.extent
        guard extent.width > 0, extent.height > 0, target.width > 0, target.height > 0 else { return CIImage(color: .black).cropped(to: target) }
        var image = source.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        if p.mirrored { image = image.transformed(by: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: extent.width, ty: 0)) }
        let scale = max(target.width / extent.width, target.height / extent.height) * max(p.zoom, 1)
        let offsetX = (extent.width * scale - target.width) / 2
        let offsetY = (extent.height * scale - target.height) / 2
        image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale).translatedBy(x: -offsetX / scale, y: -offsetY / scale))
            .cropped(to: target)

        let a = p.adjustments
        if abs(a.brightness) >= 0.001 || abs(a.contrast - 1) >= 0.001 || abs(a.saturation - 1) >= 0.001 {
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputBrightnessKey: a.brightness, kCIInputContrastKey: a.contrast, kCIInputSaturationKey: a.saturation])
        }
        if abs(a.hue) >= 0.1 {
            image = image.applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: a.hue * .pi / 180])
        }
        if a.tintStrength >= 0.001 {
            let s = a.tintStrength
            func factor(_ c: Double) -> CGFloat { 1 - s + s * CGFloat(c) }
            image = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: factor(a.tint.red), y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: factor(a.tint.green), z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: factor(a.tint.blue), w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
        }
        return image.cropped(to: target)
    }
}

final class FloatingCameraImagePipeline: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let layer = CAMetalLayer()
    private let output: AVCaptureVideoDataOutput
    private let queue = DispatchQueue(label: "com.junowoz.filefoundry.floating-camera.frames", qos: .userInteractive)
    private let commandQueue: MTLCommandQueue
    private let context: CIContext
    private let parameters = OSAllocatedUnfairLock(initialState: FloatingCameraImageParameters())
    private let inFlight = OSAllocatedUnfairLock(initialState: 0)

    /// nil when the Mac has no Metal device.
    init?(output: AVCaptureVideoDataOutput) {
        guard let device = MTLCreateSystemDefaultDevice(), let commandQueue = device.makeCommandQueue() else { return nil }
        self.output = output
        self.commandQueue = commandQueue
        context = CIContext(mtlCommandQueue: commandQueue, options: [.cacheIntermediates: false])
        super.init()
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = false
        layer.isOpaque = true
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.contentsGravity = .resize
    }

    func update(_ new: FloatingCameraImageParameters) {
        parameters.withLock { $0 = new }
    }

    /// Starts or stops taking frames. While off the output has no delegate and its connection is disabled,
    /// so the camera pipeline does no extra work.
    func setActive(_ active: Bool) {
        output.connection(with: .video)?.isEnabled = active
        if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(active ? self : nil, queue: queue)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let p = parameters.withLock { $0 }
        guard p.pixelSize.width >= 1, p.pixelSize.height >= 1, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // A frame that arrives while the last one is still on the GPU is dropped.
        guard inFlight.withLock({ count in count >= 1 ? false : { count += 1; return true }() }) else { return }
        guard let drawable = layer.nextDrawable(), let buffer = commandQueue.makeCommandBuffer() else {
            inFlight.withLock { $0 -= 1 }
            return
        }
        var sized = p
        sized.pixelSize = CGSize(width: drawable.texture.width, height: drawable.texture.height)
        let image = FloatingCameraImageFilter.render(CIImage(cvPixelBuffer: pixels), parameters: sized)
        let destination = CIRenderDestination(mtlTexture: drawable.texture, commandBuffer: buffer)
        destination.isFlipped = true
        destination.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        do { try context.startTask(toRender: image, to: destination) } catch {
            inFlight.withLock { $0 -= 1 }
            return
        }
        buffer.present(drawable)
        buffer.addCompletedHandler { [inFlight] _ in inFlight.withLock { $0 -= 1 } }
        buffer.commit()
    }
}
