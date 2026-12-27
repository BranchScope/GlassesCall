import Foundation
import CoreMedia
import UIKit
import ExternalCameraInterface
import MWDATCore
import MWDATCamera

/// The class the app finds with `NSClassFromString("RayBanMetaCameraProvider")`.
@objc(RayBanMetaCameraProvider)
public final class RayBanMetaCameraProvider: NSObject, ExternalCameraProvider {
    private let glasses: GlassesCamera

    @objc override public init() {
        self.glasses = MainActor.assumeIsolated { GlassesCamera() }
        super.init()
    }

    public var displayName: String {
        return "Ray-Ban Meta"
    }

    public var isLinked: Bool {
        return MainActor.assumeIsolated { self.glasses.isLinked }
    }

    public func prepare() {
        MainActor.assumeIsolated { self.glasses.prepare() }
    }

    public func start(stateHandler: @escaping (ExternalCameraState, String?) -> Void, frameHandler: @escaping (CMSampleBuffer) -> Void) {
        let handlers = Handlers(state: stateHandler, frame: frameHandler)
        MainActor.assumeIsolated { self.glasses.start(handlers: handlers) }
    }

    public func stop() {
        MainActor.assumeIsolated { self.glasses.stop() }
    }

    public func handleOpenURL(_ url: URL) -> Bool {
        return MainActor.assumeIsolated { self.glasses.handleOpenURL(url) }
    }
}

/// The app's callbacks. `state` is only called on the main thread, `frame` may be called on any.
private final class Handlers: @unchecked Sendable {
    let state: (ExternalCameraState, String?) -> Void
    let frame: (CMSampleBuffer) -> Void

    init(state: @escaping (ExternalCameraState, String?) -> Void, frame: @escaping (CMSampleBuffer) -> Void) {
        self.state = state
        self.frame = frame
    }
}

private struct GlassesError: LocalizedError {
    let errorDescription: String?

    init(_ text: String) {
        self.errorDescription = text
    }
}

/// Runs the whole path from "never linked" to "frames are arriving": link in Meta AI, find the glasses, open a
/// session, get camera permission, start the stream, and start again when the stream drops.
@MainActor
private final class GlassesCamera {
    private static let wasLinkedKey = "RayBanMetaCamera.wasLinked"
    private static let maximumRetries = 5

    private var isConfigured = false
    private var runTask: Task<Void, Never>?
    private var session: DeviceSession?
    private var camera: MWDATCamera.Camera?
    private var tokens = ListenerTokenBag()
    private var lastError: String?

    // MARK: - Setup

    /// Configuring the SDK can bring up iOS permission prompts, so people who never use the glasses are left alone.
    func prepare() {
        if UserDefaults.standard.bool(forKey: GlassesCamera.wasLinkedKey) {
            try? self.configure()
        }
    }

    private func configure() throws {
        guard !self.isConfigured else {
            return
        }
        do {
            try Wearables.configure()
        } catch WearablesError.alreadyConfigured {
        }
        self.isConfigured = true
    }

    var isLinked: Bool {
        return self.isConfigured && Wearables.shared.registrationState == .registered
    }

    func handleOpenURL(_ url: URL) -> Bool {
        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard queryItems.contains(where: { $0.name == "metaWearablesAction" }) else {
            return false
        }
        do {
            try self.configure()
        } catch {
            return true
        }
        Task {
            _ = try? await Wearables.shared.handleUrl(url)
        }
        return true
    }

    // MARK: - Start and stop

    func start(handlers: Handlers) {
        let previousSession = self.session
        self.stop()
        self.runTask = Task { [weak self] in
            await self?.run(handlers: handlers, after: previousSession)
        }
    }

    func stop() {
        self.runTask?.cancel()
        self.runTask = nil
        self.closeSession()
    }

    private func closeSession() {
        self.tokens.clear()
        self.tokens = ListenerTokenBag()
        self.camera?.stop()
        self.camera = nil
        self.session?.stop()
        self.session = nil
    }

    private func run(handlers: Handlers, after previousSession: DeviceSession?) async {
        let report: (ExternalCameraState, String?) -> Void = { state, message in
            if !Task.isCancelled {
                handlers.state(state, message)
            }
        }

        do {
            report(.connecting, "Connecting to your glasses…")
            try self.configure()

            // Only one session can exist at a time.
            if let previousSession {
                _ = try await self.wait(seconds: 5) { previousSession.state == .stopped }
            }

            try await self.link(report: report)

            var retries = 0
            while true {
                try Task.checkCancellation()
                do {
                    try await self.stream(handlers: handlers, report: report, onStreaming: { retries = 0 })
                } catch let error as StreamDropped {
                    self.closeSession()
                    retries += 1
                    if retries > GlassesCamera.maximumRetries {
                        throw GlassesError(error.reason ?? "The glasses stopped sending video.")
                    }
                    report(.connecting, "Reconnecting to your glasses…")
                    try await Task.sleep(for: .seconds(2))
                }
            }
        } catch {
            // After a cancel, `session` may already belong to the next run.
            if !Task.isCancelled {
                self.closeSession()
                report(.failed, "\(error.localizedDescription)\n\nPick another camera, then this one, to try again.")
            }
        }
    }

    // MARK: - Steps

    private func link(report: (ExternalCameraState, String?) -> Void) async throws {
        let wearables = Wearables.shared

        // Right after launch the SDK needs a moment to read the saved registration.
        _ = try await self.wait(seconds: 5) { wearables.registrationState != .unavailable }

        try Task.checkCancellation()
        if wearables.registrationState != .registered {
            report(.connecting, "Allow this app in Meta AI, then come back here.")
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
        UserDefaults.standard.set(true, forKey: GlassesCamera.wasLinkedKey)
    }

    /// Returns only by throwing: `StreamDropped` when it is worth trying again, anything else when it is not.
    private func stream(handlers: Handlers, report: (ExternalCameraState, String?) -> Void, onStreaming: () -> Void) async throws {
        let wearables = Wearables.shared
        self.lastError = nil

        // Uncompressed frames are delivered only while the app is on screen.
        while UIApplication.shared.applicationState == .background {
            try await Task.sleep(for: .milliseconds(500))
        }

        let selector = AutoDeviceSelector(wearables: wearables)
        if selector.activeDevice == nil {
            report(.connecting, "Put your glasses on and keep them near the phone.")
            guard try await self.wait(seconds: 60, until: { selector.activeDevice != nil }) else {
                throw GlassesError("No glasses found. Check that they are connected in Meta AI.")
            }
        }
        report(.connecting, "Connecting to your glasses…")

        try Task.checkCancellation()
        let session: DeviceSession
        do {
            session = try wearables.createSession(deviceSelector: selector)
            self.session = session
            session.errorPublisher.listen { [weak self] error in
                let text = error.localizedDescription
                Task { @MainActor [weak self] in
                    if self?.session === session {
                        self?.lastError = text
                    }
                }
            }.store(in: self.tokens)
            try session.start()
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
            report(.connecting, "Allow camera access in Meta AI, then come back here.")
            guard try await wearables.requestPermission(.camera) == .granted else {
                throw GlassesError("Camera access was not allowed in Meta AI.")
            }
            report(.connecting, "Connecting to your glasses…")
        }
        try Task.checkCancellation()

        // Bluetooth is the bottleneck. Meta's guide: asking for less gives a better picture than heavy compression.
        let configuration = StreamConfiguration(videoCodec: .raw, resolution: .medium, frameRate: 24)
        guard let camera = try session.addCamera(config: configuration) else {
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
        stream.videoFramePublisher.listen { frame in
            let sampleBuffer = frame.sampleBuffer
            if CMSampleBufferGetImageBuffer(sampleBuffer) != nil {
                handlers.frame(sampleBuffer)
            }
        }.store(in: self.tokens)
        stream.start()

        let startTime = ProcessInfo.processInfo.systemUptime
        var hasStreamed = false
        var reportedState: ExternalCameraState?
        while true {
            let state = stream.state
            switch state {
            case .streaming:
                if reportedState != .streaming {
                    hasStreamed = true
                    reportedState = .streaming
                    onStreaming()
                    report(.streaming, nil)
                }
            case .paused:
                if reportedState != .paused {
                    reportedState = .paused
                    report(.paused, "Paused. Tap the touchpad on your glasses to go on.")
                }
            default:
                if reportedState == .streaming || reportedState == .paused {
                    reportedState = .connecting
                    report(.connecting, "Reconnecting to your glasses…")
                }
            }

            let hasTimedOut = !hasStreamed && ProcessInfo.processInfo.systemUptime - startTime > 45
            if session.state == .stopped || (hasStreamed && state == .stopped) || hasTimedOut {
                throw StreamDropped(reason: self.lastError)
            }
            try await Task.sleep(for: .milliseconds(300))
        }
    }

    private struct StreamDropped: Error {
        let reason: String?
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
