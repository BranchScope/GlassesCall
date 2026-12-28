import AVFoundation
import Observation

/// The iPhone's own camera, front or back. Records no sound: that is CallAudio's business.
@MainActor
@Observable
final class PhoneCamera {
    enum State: Equatable {
        case off
        case starting
        case running
        /// iOS gives the camera only to the app on the screen.
        case paused
        case failed(String)
    }

    private(set) var state: State = .off

    /// Called on a thread of its own. The second value is when the picture was taken, in seconds.
    @ObservationIgnored var frameHandler: (@Sendable (CVPixelBuffer, Double) -> Void)? {
        didSet {
            self.capture.setFrameHandler(self.frameHandler)
        }
    }

    @ObservationIgnored private let capture = PhoneCapture()
    /// Tells news of an earlier start from news of this one.
    @ObservationIgnored private var run = 0

    init() {
        self.capture.stateHandler = { [weak self] run, state in
            Task { @MainActor [weak self] in
                self?.follow(state, of: run)
            }
        }
    }

    func start(_ position: AVCaptureDevice.Position, isLowPower: Bool) {
        self.run += 1
        let run = self.run
        self.state = .starting
        Task {
            let isAllowed = await AVCaptureDevice.requestAccess(for: .video)
            guard run == self.run else {
                return
            }
            if isAllowed {
                self.capture.start(position, isLowPower: isLowPower, run: run)
            } else {
                self.follow(.failed("Allow the camera in Settings > Privacy & Security > Camera."), of: run)
            }
        }
    }

    func stop() {
        self.run += 1
        self.state = .off
        self.capture.stop()
    }

    private func follow(_ state: State, of run: Int) {
        guard run == self.run, self.state != state else {
            return
        }
        self.state = state
        switch state {
        case .off, .starting:
            break
        case .running:
            CallLog.shared.write(.video, "The iPhone's camera is on.")
        case .paused:
            CallLog.shared.write(.video, "iOS paused the iPhone's camera.")
        case let .failed(text):
            CallLog.shared.write(.video, "The iPhone's camera does not work: \(text)", level: .error)
        }
    }
}

/// Starting a camera takes a moment, so all of it happens on a queue of its own.
private final class PhoneCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    var stateHandler: ((Int, PhoneCamera.State) -> Void)?

    private let queue = DispatchQueue(label: "phone-camera", qos: .userInitiated)
    private let frameQueue = DispatchQueue(label: "phone-camera-frames", qos: .userInitiated)
    private let lock = NSLock()
    private var frameHandler: (@Sendable (CVPixelBuffer, Double) -> Void)?

    // Used on the queue only.
    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    private var run = 0

    override init() {
        super.init()
        // Otherwise it would change the sound of the call.
        self.session.automaticallyConfiguresApplicationAudioSession = false
        self.output.alwaysDiscardsLateVideoFrames = true
        self.output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        self.output.setSampleBufferDelegate(self, queue: self.frameQueue)

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(self.wasInterrupted), name: AVCaptureSession.wasInterruptedNotification, object: self.session)
        center.addObserver(self, selector: #selector(self.interruptionEnded), name: AVCaptureSession.interruptionEndedNotification, object: self.session)
        center.addObserver(self, selector: #selector(self.hadError), name: AVCaptureSession.runtimeErrorNotification, object: self.session)
    }

    func setFrameHandler(_ handler: (@Sendable (CVPixelBuffer, Double) -> Void)?) {
        self.lock.withLock {
            self.frameHandler = handler
        }
    }

    func start(_ position: AVCaptureDevice.Position, isLowPower: Bool, run: Int) {
        self.queue.async {
            self.run = run
            do {
                try self.configure(position, isLowPower: isLowPower)
                if !self.session.isRunning {
                    self.session.startRunning()
                }
                self.stateHandler?(run, self.session.isRunning ? .running : .paused)
            } catch {
                self.stateHandler?(run, .failed(error.localizedDescription))
            }
        }
    }

    func stop() {
        self.queue.async {
            self.rotationObservation = nil
            self.rotation = nil
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    private struct CameraError: LocalizedError {
        let errorDescription: String?
    }

    private func configure(_ position: AVCaptureDevice.Position, isLowPower: Bool) throws {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position) else {
            throw CameraError(errorDescription: "It was not found.")
        }
        let input = try AVCaptureDeviceInput(device: device)

        self.session.beginConfiguration()
        self.session.inputs.forEach(self.session.removeInput)
        // More than 720 lines do not get through Telegram's calls.
        let preset = isLowPower ? AVCaptureSession.Preset.iFrame960x540 : .hd1280x720
        self.session.sessionPreset = .high
        guard self.session.canAddInput(input) else {
            self.session.commitConfiguration()
            throw CameraError(errorDescription: "It is in use.")
        }
        self.session.addInput(input)
        if self.session.canSetSessionPreset(preset) {
            self.session.sessionPreset = preset
        }
        if !self.session.outputs.contains(self.output), self.session.canAddOutput(self.output) {
            self.session.addOutput(self.output)
        }
        self.session.commitConfiguration()

        let rate: Int32 = isLowPower ? 15 : 30
        if device.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= Double(rate) && Double(rate) <= $0.maxFrameRate }) {
            try device.lockForConfiguration()
            device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: rate)
            device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: rate)
            device.unlockForConfiguration()
        }

        // The picture stays upright however the phone is held, also with the rotation lock on.
        let rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        self.rotation = rotation
        self.turn(to: rotation.videoRotationAngleForHorizonLevelCapture)
        self.rotationObservation = rotation.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.new]) { [weak self] _, change in
            guard let angle = change.newValue else {
                return
            }
            self?.queue.async {
                self?.turn(to: angle)
            }
        }
    }

    private func turn(to angle: CGFloat) {
        if let connection = self.output.connection(with: .video), connection.isVideoRotationAngleSupported(angle), connection.videoRotationAngle != angle {
            connection.videoRotationAngle = angle
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) {
            self.lock.withLock { self.frameHandler }?(pixelBuffer, CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds)
        }
    }

    @objc private func wasInterrupted() {
        self.queue.async {
            self.stateHandler?(self.run, .paused)
        }
    }

    @objc private func interruptionEnded() {
        self.queue.async {
            self.stateHandler?(self.run, .running)
        }
    }

    @objc private func hadError(_ notification: Notification) {
        let error = notification.userInfo?[AVCaptureSessionErrorKey] as? Error
        self.queue.async {
            self.stateHandler?(self.run, .failed(error?.localizedDescription ?? "It stopped."))
        }
    }
}
