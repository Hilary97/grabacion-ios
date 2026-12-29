import AVFoundation
import SwiftUI

/// Video only: the audio of a video is the app's own input, never a mic iOS picks.
/// The session is configured, started and stopped on `queue`.
final class Camera: NSObject, @unchecked Sendable, AVCaptureVideoDataOutputSampleBufferDelegate {
    struct Setup {
        let videoSettings: [String: Any]
        let transform: CGAffineTransform
        let clock: CMClock
    }

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "dev.hilary.grabacion.camera")
    private let output = AVCaptureVideoDataOutput()
    /// Confined to `queue`.
    private var rotation: AVCaptureDevice.RotationCoordinator?
    /// Confined to `VideoRecorder.queue`.
    private var recorder: VideoRecorder?
    private var broadcast: (@Sendable (CMSampleBuffer) -> Void)?
    /// Confined to `queue`. Set while broadcasting: frames come out already turned by this much.
    private var liveAngle: CGFloat?
    /// What the connection had before the broadcast turned it.
    private var restingAngle: CGFloat?

    /// False when the camera could not be opened.
    func start(front: Bool) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let ready = configure(front ? .front : .back)
                if ready, !session.isRunning { session.startRunning() }
                continuation.resume(returning: ready && session.isRunning)
            }
        }
    }

    func stop() {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }

    private func configure(_ position: AVCaptureDevice.Position) -> Bool {
        if (session.inputs.first as? AVCaptureDeviceInput)?.device.position == position { return true }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.automaticallyConfiguresApplicationAudioSession = false
        session.inputs.forEach(session.removeInput)
        session.sessionPreset = .hd1920x1080
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
              let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input)
        else { return false }
        session.addInput(input)
        if !session.outputs.contains(output) {
            guard session.canAddOutput(output) else { return false }
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: VideoRecorder.queue)
            session.addOutput(output)
        }
        do {
            try device.lockForConfiguration()
            let frame = CMTime(value: 1, timescale: 30)
            device.activeVideoMinFrameDuration = frame
            device.activeVideoMaxFrameDuration = frame
            device.unlockForConfiguration()
        } catch {
            log.error("frame rate: \(error)")
        }
        rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        restingAngle = nil
        turnFrames()
        return true
    }

    /// The angle that leaves the picture upright for how the phone is held now.
    func uprightAngle() -> CGFloat? {
        queue.sync { session.isRunning ? rotation?.videoRotationAngleForHorizonLevelCapture : nil }
    }

    /// RTMP carries no rotation, so the pixels themselves are turned. `frames` runs on the video queue.
    func startBroadcast(angle: CGFloat, frames: @escaping @Sendable (CMSampleBuffer) -> Void) {
        queue.async { [self] in
            liveAngle = angle
            turnFrames()
            VideoRecorder.queue.async { self.broadcast = frames }
        }
    }

    func stopBroadcast() {
        queue.async { [self] in
            VideoRecorder.queue.async { self.broadcast = nil }
            liveAngle = nil
            turnFrames()
        }
    }

    /// Call on `queue`. A file keeps the sensor's pixels and a transform instead: angle 0.
    private func turnFrames() {
        guard let connection = output.connection(with: .video) else { return }
        guard let started = liveAngle else {
            if let restingAngle { connection.videoRotationAngle = restingAngle }
            restingAngle = nil
            return
        }
        if restingAngle == nil { restingAngle = connection.videoRotationAngle }
        var angle = started
        // The other camera has other angles: the broadcast keeps being vertical or landscape.
        if let now = rotation?.videoRotationAngleForHorizonLevelCapture {
            let vertical = { (value: CGFloat) in Int(value) % 180 == 90 }
            if vertical(now) == vertical(started) {
                angle = now
            } else if !vertical(started) {
                // Front and back mirror each other sideways: 0 becomes 180.
                angle = (540 - started).truncatingRemainder(dividingBy: 360)
            }
        }
        if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
    }

    /// What a new take needs. The orientation is the one the phone is held in now.
    func setup() -> Setup? {
        queue.sync {
            let codec: AVVideoCodecType = output.availableVideoCodecTypesForAssetWriter(writingTo: .mov)
                .contains(.hevc) ? .hevc : .h264
            guard session.isRunning, let rotation,
                  let settings = output.recommendedVideoSettings(forVideoCodecType: codec, assetWriterOutputFileType: .mov)
            else { return nil }
            let angle = rotation.videoRotationAngleForHorizonLevelCapture
            return Setup(
                videoSettings: settings,
                transform: CGAffineTransform(rotationAngle: angle * .pi / 180),
                clock: session.synchronizationClock ?? CMClockGetHostTimeClock()
            )
        }
    }

    func record(to next: VideoRecorder?) {
        VideoRecorder.queue.async { self.recorder = next }
    }

    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        recorder?.appendVideo(sampleBuffer)
        if let broadcast, let timed = onHostClock(sampleBuffer) { broadcast(timed) }
    }

    /// The broadcast times audio and video on the host clock.
    private func onHostClock(_ sample: CMSampleBuffer) -> CMSampleBuffer? {
        let host = CMClockGetHostTimeClock()
        guard let clock = session.synchronizationClock, clock !== host else { return sample }
        var timing = CMSampleTimingInfo(
            duration: sample.duration,
            presentationTimeStamp: CMSyncConvertTime(sample.presentationTimeStamp, from: clock, to: host),
            decodeTimeStamp: .invalid
        )
        var copy: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(
            allocator: nil, sampleBuffer: sample, sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleBufferOut: &copy
        )
        return copy
    }
}

/// Upright in every interface orientation. Only the preview: what is recorded or streamed
/// takes its angle from how the phone is held, above.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    /// The preview connection is new after the session opens or changes camera.
    var ready = false
    var front = false

    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer? { layer as? AVCaptureVideoPreviewLayer }
        private var observation: NSKeyValueObservation?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // Turning from one landscape to the other changes no size: the scene has to tell.
            observation = window?.windowScene?.observe(\.effectiveGeometry) { [weak self] _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.turn() } }
            }
            turn()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            turn()
        }

        func turn() {
            guard let orientation = window?.windowScene?.interfaceOrientation, let connection = preview?.connection
            else { return }
            let front = connection.inputPorts.first?.sourceDevicePosition == .front
            // Front and back mirror each other sideways.
            let angle: CGFloat = switch orientation {
            case .landscapeRight: front ? 180 : 0
            case .landscapeLeft: front ? 0 : 180
            case .portraitUpsideDown: 270
            default: 90
            }
            if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
        }
    }

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        view.preview?.session = session
        return view
    }

    func updateUIView(_ view: LayerView, context: Context) {
        view.preview?.videoGravity = .resizeAspect
        view.turn()
    }
}
