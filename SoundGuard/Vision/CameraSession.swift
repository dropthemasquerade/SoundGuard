import AVFoundation
import CoreVideo
import Foundation

/// Foreground camera. It does not take the audio session, so listening can keep the microphone.
final class CameraSession: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    var onFrame: ((CVPixelBuffer) -> Void)?

    private let control = DispatchQueue(label: "soundguard.camera.control")
    private let frames = DispatchQueue(label: "soundguard.camera.frames")
    private let output = AVCaptureVideoDataOutput()
    private let state = NSLock()
    private var device: AVCaptureDevice?
    private var configured = false
    private var accepting = false
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    private weak var previewLayer: AVCaptureVideoPreviewLayer?

    func start() throws {
        try configureIfNeeded()
        if let previewLayer {
            bind(preview: previewLayer)
        }
        state.lock()
        accepting = true
        state.unlock()
        let session = self.session
        control.async {
            if !session.isRunning {
                session.startRunning()
            }
        }
    }

    func stop() {
        state.lock()
        accepting = false
        state.unlock()
        let session = self.session
        control.async {
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    /// Stops the live session and returns on the main queue once the camera is released.
    func stopForStillCapture(_ done: @escaping () -> Void) {
        state.lock()
        accepting = false
        state.unlock()
        let session = self.session
        control.async {
            if session.isRunning {
                session.stopRunning()
            }
            DispatchQueue.main.async(execute: done)
        }
    }

    func bind(preview: AVCaptureVideoPreviewLayer) {
        previewLayer = preview
        preview.session = session
        preview.videoGravity = .resizeAspectFill
        guard let device else { return }
        let rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: preview)
        self.rotation = rotation
        apply(preview: preview, rotation: rotation)
        rotationObservation = rotation.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.new]) { [weak self, weak preview] coordinator, _ in
            guard let preview else { return }
            DispatchQueue.main.async {
                self?.apply(preview: preview, rotation: coordinator)
            }
        }
    }

    private func configureIfNeeded() throws {
        guard !configured else { return }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            throw VisualError.cameraUnavailable
        }
        session.beginConfiguration()
        session.sessionPreset = .hd1280x720
        session.automaticallyConfiguresApplicationAudioSession = false
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            throw VisualError.cameraUnavailable
        }
        session.addInput(input)
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        output.setSampleBufferDelegate(self, queue: frames)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            throw VisualError.cameraUnavailable
        }
        session.addOutput(output)
        session.commitConfiguration()
        self.device = device
        configured = true
    }

    private func apply(preview: AVCaptureVideoPreviewLayer, rotation: AVCaptureDevice.RotationCoordinator) {
        let captureAngle = rotation.videoRotationAngleForHorizonLevelCapture
        let previewAngle = rotation.videoRotationAngleForHorizonLevelPreview
        if let connection = output.connection(with: .video), connection.isVideoRotationAngleSupported(captureAngle) {
            connection.videoRotationAngle = captureAngle
        }
        if let connection = preview.connection, connection.isVideoRotationAngleSupported(previewAngle) {
            connection.videoRotationAngle = previewAngle
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        state.lock()
        let open = accepting
        state.unlock()
        guard open, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        onFrame?(buffer)
    }
}
