import AVFAudio
import CoreMedia
import CoreVideo
import Foundation
import MWDATCamera
import MWDATCore
import Observation
import os
import UIKit

/// The camera of the Ray-Ban Meta glasses. Runs the whole path from "never linked" to "pictures are arriving": link in
/// Meta AI, find the glasses, open a session, get camera permission, start the stream, and start again when it drops.
@MainActor
@Observable
final class GlassesCamera {
    enum State: Equatable {
        case off
        case connecting(String)
        case streaming
        case paused(String)
        case failed(String)

        /// What to show in place of the picture.
        var message: String? {
            switch self {
            case .off, .streaming:
                return nil
            case let .connecting(text), let .paused(text), let .failed(text):
                return text
            }
        }
    }

    /// What is asked of the glasses. Not offered: 720 x 1280, which needs more than Bluetooth can carry.
    enum Size: String, CaseIterable {
        /// 360 x 640
        case smooth
        /// 504 x 896
        case sharp
        /// 360 x 640, with half the pictures: less work for the glasses and for Bluetooth
        case saver

        var width: Int { return self == .sharp ? 504 : 360 }
        var height: Int { return self == .sharp ? 896 : 640 }
        /// Pictures a second. Measured on an iPhone 16 Pro with sound on the same Bluetooth connection: the large picture
        /// broke down at 24 after half a minute and held at 15. The small one at 30 is as many pixels as that.
        var rate: Int { return self == .smooth ? 30 : 15 }
        fileprivate var resolution: StreamingResolution { return self == .sharp ? .medium : .low }
    }

    /// Of the microphone inside the video stream.
    enum SoundRate: Int, CaseIterable {
        case rate48000 = 48000
        case rate44100 = 44100
        case rate16000 = 16000

        fileprivate var sampleRate: AudioSampleRate {
            switch self {
            case .rate48000:
                return .rate48000
            case .rate44100:
                return .rate44100
            case .rate16000:
                return .rate16000
            }
        }
    }

    /// Used from the next start on, like `soundRate`.
    var size = Size.smooth
    /// nil leaves the microphone out of the video stream.
    @ObservationIgnored var soundRate: SoundRate?

    private(set) var state: State = .off

    struct Battery: Equatable {
        /// In percent.
        let level: Int
        let isCharging: Bool
    }

    /// nil while the glasses are out of reach or do not say.
    private(set) var battery: Battery?

    /// Called on any thread.
    /// The second value is when the glasses took the picture, in seconds of their own clock.
    @ObservationIgnored var frameHandler: (@Sendable (CVPixelBuffer, Double) -> Void)?
    /// The glasses are connected and about to film. Meta wants their sound to be ready before that.
    @ObservationIgnored var soundHandler: (@MainActor () async -> Void)?
    /// The microphone inside the video stream. Called on any thread.
    @ObservationIgnored var microphoneHandler: (@Sendable (AVAudioPCMBuffer) -> Void)?
    /// That microphone does not work. `soundRate` is nil from then on, and the stream starts again without it.
    @ObservationIgnored var microphoneFailureHandler: (@MainActor () -> Void)?

    private static let wasLinkedKey = "GlassesCamera.wasLinked"
    private static let maximumRetries = 5

    @ObservationIgnored private var isConfigured = false
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var session: DeviceSession?
    @ObservationIgnored private var camera: MWDATCamera.Camera?
    @ObservationIgnored private var tokens = ListenerTokenBag()
    @ObservationIgnored private var lastError: String?

    // MARK: - Setup

    /// Setting up the SDK can bring up iOS permission prompts, so it waits until the glasses are wanted.
    func prepare() {
        if UserDefaults.standard.bool(forKey: Self.wasLinkedKey) {
            try? self.configure()
        }
    }

    private func configure() throws {
        guard !self.isConfigured else {
            return
        }
        do {
            try SlowSteps.shared.run("starting Meta's software") { try Wearables.configure() }
        } catch WearablesError.alreadyConfigured {
        }
        self.isConfigured = true
    }

    /// Meta AI comes back to the app with a link.
    func handle(_ url: URL) {
        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard queryItems.contains(where: { $0.name == "metaWearablesAction" }), (try? self.configure()) != nil else {
            return
        }
        Task {
            _ = try? await Wearables.shared.handleUrl(url)
        }
    }

    /// Runs while a call is on the screen. Also works before the camera is on, once the glasses have been linked.
    func watchBattery() async {
        UIDevice.current.isBatteryMonitoringEnabled = true
        var loggedLevel: Int?
        while !Task.isCancelled {
            let battery = self.readBattery()
            if self.battery != battery {
                self.battery = battery
            }
            if let battery, loggedLevel.map({ abs($0 - battery.level) >= 2 }) ?? true {
                loggedLevel = battery.level
                CallLog.shared.write(.glasses, "The glasses' battery is at \(battery.level) %\(battery.isCharging ? ", charging" : ""), the iPhone's at \(Int((UIDevice.current.batteryLevel * 100).rounded())) %.")
            }
            try? await Task.sleep(for: .seconds(5))
        }
    }

    /// Whether they can be turned on. Also true while they are not linked yet, because linking comes first then.
    func canStart() async -> Bool {
        guard UserDefaults.standard.bool(forKey: Self.wasLinkedKey), (try? self.configure()) != nil else {
            return true
        }
        // The SDK can need a moment to notice glasses that were just switched on.
        let canStart = try? await self.wait(seconds: 1) {
            switch Wearables.shared.registrationState {
            case .registered:
                return self.isInReach
            case .unavailable:
                return false
            default:
                return true
            }
        }
        return canStart ?? false
    }

    /// Whether Meta AI has linked them to this app.
    var isLinked: Bool {
        return self.isConfigured && Wearables.shared.registrationState == .registered
    }

    /// Whether any are connected to the iPhone.
    var isInReach: Bool {
        guard self.isConfigured else {
            return false
        }
        let wearables = Wearables.shared
        return wearables.devices.contains { wearables.deviceForIdentifier($0)?.linkState == .connected }
    }

    private func readBattery() -> Battery? {
        guard self.isConfigured else {
            return nil
        }
        let wearables = Wearables.shared
        // The glasses in use come first, in case there are several.
        let identifiers = [self.session?.deviceId].compactMap { $0 } + wearables.devices
        for identifier in identifiers {
            if let device = wearables.deviceForIdentifier(identifier), device.linkState == .connected, let level = device.batteryLevel {
                return Battery(level: level, isCharging: device.chargingState == .charging)
            }
        }
        return nil
    }

    // MARK: - Start and stop

    func start() {
        let previousSession = self.session
        self.stop()
        self.state = .connecting("Connecting to your glasses…")
        self.runTask = Task { [weak self] in
            await self?.run(after: previousSession)
        }
    }

    func stop() {
        self.runTask?.cancel()
        self.runTask = nil
        self.closeSession()
        self.state = .off
    }

    private func closeSession() {
        self.tokens.clear()
        self.tokens = ListenerTokenBag()
        SlowSteps.shared.run("closing the connection to the glasses") {
            self.camera?.stop()
            self.session?.stop()
        }
        self.camera = nil
        self.session = nil
    }

    private func report(_ state: State) {
        if !Task.isCancelled, self.state != state {
            self.state = state
            switch state {
            case .off:
                break
            case .streaming:
                CallLog.shared.write(.glasses, "The glasses are sending video.")
            case let .connecting(text), let .paused(text):
                CallLog.shared.write(.glasses, text)
            case let .failed(text):
                CallLog.shared.write(.glasses, text, level: .error)
            }
        }
    }

    private func run(after previousSession: DeviceSession?) async {
        do {
            try self.configure()

            // Only one session can exist at a time.
            if let previousSession {
                _ = try await self.wait(seconds: 5) { previousSession.state == .stopped }
            }

            try await self.link()

            var retries = 0
            while true {
                try Task.checkCancellation()
                do {
                    try await self.stream(onStreaming: { retries = 0 })
                } catch let error as StreamDropped {
                    if !Task.isCancelled {
                        CallLog.shared.write(.glasses, "The video from the glasses stopped: \(error.reason ?? "no reason given")", level: .warning)
                    }
                    self.closeSession()
                    retries += 1
                    if retries > Self.maximumRetries {
                        throw GlassesError(error.reason ?? "The glasses stopped sending video.")
                    }
                    self.report(.connecting("Reconnecting to your glasses…"))
                    try await Task.sleep(for: .seconds(2))
                }
            }
        } catch {
            // After a cancel, `session` may already belong to the next run.
            if !Task.isCancelled {
                self.closeSession()
                self.report(.failed(error.localizedDescription))
            }
        }
    }

    // MARK: - Steps

    private func link() async throws {
        let wearables = Wearables.shared

        // Right after launch the SDK needs a moment to read the saved registration.
        _ = try await self.wait(seconds: 5) { wearables.registrationState != .unavailable }

        try Task.checkCancellation()
        if wearables.registrationState != .registered {
            self.report(.connecting("Allow this app in Meta AI, then come back here."))
            if wearables.registrationState != .registering {
                do {
                    try await wearables.startRegistration()
                } catch RegistrationError.alreadyRegistered {
                }
            }
            guard try await self.wait(seconds: 300, until: { wearables.registrationState == .registered }) else {
                throw GlassesError("Meta AI did not confirm the link. Check that Developer Mode is on in Meta AI.")
            }
        }
        UserDefaults.standard.set(true, forKey: Self.wasLinkedKey)
    }

    /// Returns only by throwing: `StreamDropped` when it is worth trying again, anything else when it is not.
    private func stream(onStreaming: () -> Void) async throws {
        let wearables = Wearables.shared
        self.lastError = nil

        // Uncompressed frames are delivered only while the app is on screen.
        while UIApplication.shared.applicationState == .background {
            try await Task.sleep(for: .milliseconds(500))
        }

        let selector = AutoDeviceSelector(wearables: wearables)
        if selector.activeDevice == nil {
            self.report(.connecting("Put your glasses on and keep them near the phone."))
            guard try await self.wait(seconds: 60, until: { selector.activeDevice != nil }) else {
                throw GlassesError("No glasses found. Check that they are connected in Meta AI.")
            }
        }
        self.report(.connecting("Connecting to your glasses…"))

        try Task.checkCancellation()
        let session: DeviceSession
        do {
            session = try SlowSteps.shared.run("opening the connection to the glasses") { try wearables.createSession(deviceSelector: selector) }
            self.session = session
            session.errorPublisher.listen { [weak self] error in
                let text = error.localizedDescription
                Task { @MainActor [weak self] in
                    if self?.session === session {
                        self?.lastError = text
                    }
                }
            }.store(in: self.tokens)
            try SlowSteps.shared.run("starting the connection to the glasses") { try session.start() }
        } catch DeviceSessionError.datAppOnTheGlassesUpdateRequired {
            try? await wearables.openDATGlassesAppUpdate()
            throw GlassesError("Your glasses need an update. Install it in Meta AI, then try again.")
        }

        // A new session may report `stopped` or `idle` until it gets going, so only a stop after that counts.
        var hasBegun = false
        let isStarted = try await self.wait(seconds: 45) {
            switch session.state {
            case .started:
                return true
            case .starting:
                hasBegun = true
                return false
            case .stopped:
                return hasBegun
            default:
                return false
            }
        }
        guard isStarted, session.state == .started else {
            throw StreamDropped(reason: self.lastError ?? "The glasses did not answer.")
        }

        if try await wearables.checkPermissionStatus(.camera) != .granted {
            try Task.checkCancellation()
            self.report(.connecting("Allow camera access in Meta AI, then come back here."))
            guard try await wearables.requestPermission(.camera) == .granted else {
                throw GlassesError("Camera access was not allowed in Meta AI.")
            }
            self.report(.connecting("Connecting to your glasses…"))
        }
        try Task.checkCancellation()
        if self.soundRate != nil, !(await self.mayUseMicrophone()) {
            try Task.checkCancellation()
            self.giveUpMicrophone("Meta AI did not allow it.")
        }
        try Task.checkCancellation()
        await self.soundHandler?()
        try Task.checkCancellation()

        let soundRate = self.soundRate
        let sound = soundRate.map { ", with its microphone at \($0.rawValue) Hz in the video" } ?? ""
        CallLog.shared.write(.glasses, "Asking the glasses for \(self.size.width) x \(self.size.height) at \(self.size.rate) pictures a second\(sound).")
        let configuration = StreamConfiguration(
            videoCodec: .raw,
            audioCodec: soundRate.map { .pcm(sampleRate: $0.sampleRate, numberOfChannels: 1) },
            resolution: self.size.resolution,
            frameRate: UInt(self.size.rate)
        )
        let openedCamera: MWDATCamera.Camera?
        do {
            openedCamera = try SlowSteps.shared.run("opening the glasses' camera") { try session.addCamera(config: configuration) }
        } catch where soundRate != nil {
            self.giveUpMicrophone(error.localizedDescription)
            throw StreamDropped(reason: error.localizedDescription)
        }
        guard let camera = openedCamera else {
            throw StreamDropped(reason: self.lastError ?? "The camera on the glasses is busy.")
        }
        self.camera = camera
        let stream = camera.stream

        stream.errorPublisher.listen { [weak self] error in
            let text = error.localizedDescription
            Task { @MainActor [weak self] in
                if self?.camera === camera {
                    self?.lastError = text
                }
            }
        }.store(in: self.tokens)
        let frameHandler = self.frameHandler
        stream.videoFramePublisher.listen { frame in
            if let pixelBuffer = CMSampleBufferGetImageBuffer(frame.sampleBuffer) {
                frameHandler?(pixelBuffer, CMSampleBufferGetPresentationTimeStamp(frame.sampleBuffer).seconds)
            }
        }.store(in: self.tokens)
        let hasHeard = OSAllocatedUnfairLock(initialState: false)
        if soundRate != nil {
            let microphoneHandler = self.microphoneHandler
            stream.audioFramePublisher.listen { frame in
                hasHeard.withLock { $0 = true }
                microphoneHandler?(frame.pcmBuffer)
            }.store(in: self.tokens)
        }
        SlowSteps.shared.run("starting the glasses' camera") { stream.start() }

        let startTime = ProcessInfo.processInfo.systemUptime
        var streamingSince = 0.0
        var hasStreamed = false
        while true {
            let streamState = stream.state
            switch streamState {
            case .streaming:
                if !hasStreamed {
                    hasStreamed = true
                    streamingSince = ProcessInfo.processInfo.systemUptime
                    onStreaming()
                }
                self.report(.streaming)
            case .paused:
                self.report(.paused("Paused. Tap the touchpad on your glasses to go on."))
            default:
                if hasStreamed {
                    self.report(.connecting("Reconnecting to your glasses…"))
                }
            }

            let hasTimedOut = !hasStreamed && ProcessInfo.processInfo.systemUptime - startTime > 45
            let isMissingSound = soundRate != nil && !hasHeard.withLock { $0 }
            if isMissingSound, streamState == .streaming, ProcessInfo.processInfo.systemUptime - streamingSince > 8 {
                self.giveUpMicrophone("No sound arrived.")
                throw StreamDropped(reason: "Starting again without the microphone in the video.")
            }
            if session.state == .stopped || (hasStreamed && streamState == .stopped) || hasTimedOut {
                if isMissingSound {
                    self.giveUpMicrophone(self.lastError ?? "The video did not start with it.")
                }
                throw StreamDropped(reason: self.lastError)
            }
            try await Task.sleep(for: .milliseconds(300))
        }
    }

    /// Only for the microphone inside the video stream. The one for calls works without asking Meta AI.
    private func mayUseMicrophone() async -> Bool {
        let wearables = Wearables.shared
        do {
            if try await wearables.checkPermissionStatus(.microphone) == .granted {
                return true
            }
            guard !Task.isCancelled else {
                return false
            }
            self.report(.connecting("Allow the microphone in Meta AI, then come back here."))
            let isAllowed = try await wearables.requestPermission(.microphone) == .granted
            self.report(.connecting("Connecting to your glasses…"))
            return isAllowed
        } catch {
            CallLog.shared.write(.glasses, "Meta AI could not be asked for the microphone: \(error.localizedDescription)", level: .warning)
            return false
        }
    }

    private func giveUpMicrophone(_ reason: String) {
        CallLog.shared.write(.glasses, "The microphone in the video does not work: \(reason) Using the glasses' voice microphone.", level: .warning)
        self.soundRate = nil
        self.microphoneFailureHandler?()
    }

    private struct StreamDropped: Error {
        let reason: String?
    }

    private struct GlassesError: LocalizedError {
        let errorDescription: String?

        init(_ text: String) {
            self.errorDescription = text
        }
    }

    /// Waits until `condition` holds. Returns false when it still does not after `seconds`.
    private func wait(seconds: Double, until condition: () -> Bool) async throws -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while !condition() {
            if ProcessInfo.processInfo.systemUptime > deadline {
                return false
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        return true
    }
}
