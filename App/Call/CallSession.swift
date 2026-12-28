import AVFoundation
import Foundation
import NTGCalls
import Observation
import UIKit

/// One group call from joining to leaving. Brings together Telegram (who is there, may I speak), ntgcalls (sound and
/// pictures), the phone's sound and the glasses.
@MainActor
@Observable
final class CallSession: Identifiable {
    enum Phase: Equatable {
        case joining
        case connected
        case reconnecting
        case ended(String?)
    }

    /// Someone else's camera or shared screen.
    struct RemotePicture: Identifiable {
        let id: String
        let participantId: Int64
        let isScreen: Bool
        let feed: VideoFeed
    }

    struct CallError: LocalizedError {
        let errorDescription: String?
    }

    let call: CallInfo
    let glasses: GlassesCamera

    private(set) var phase: Phase = .joining
    /// Nobody hears you until you want it.
    private(set) var isMuted = true
    /// Telegram does not let us speak until an admin allows it.
    private(set) var isMutedByAdmin = false
    /// The sound in use. Without the glasses' camera it is the iPhone's.
    private(set) var microphone: CallAudio.Microphone = .phone
    /// Set only when it changes, so that the screen is not drawn again every second.
    private(set) var audioProblem: String?
    /// Our video is wanted. Whether pictures are arriving is in `glasses.state` and `phoneCamera.state`.
    private(set) var isCameraOn = false
    private(set) var cameraSource = CallSettings.saved.camera
    private(set) var isLowPower = CallSettings.saved.isLowPower
    private(set) var participants: [Int64: Participant] = [:]
    private(set) var names: [Int64: String] = [:]
    /// Who is to be heard right now.
    private(set) var speakers: Set<Int64> = []
    /// How many people Telegram counts. It does not list everyone in a large call.
    private(set) var participantCount = 0
    private(set) var hasEveryParticipant = false
    /// Muting someone and changing their volume counts for everyone.
    private(set) var canManage = false
    private(set) var pictures: [RemotePicture] = []
    var problem: String?
    /// Glasses that are not connected were asked for, with this choice. The screen says so and asks what to do.
    var missingGlasses: CameraSource?
    /// For a few seconds after the camera was changed without anybody asking for it.
    private(set) var cameraNotice: String?
    /// Where the small picture of two cameras is.
    private(set) var bubbleCorner = UserDefaults.standard.string(forKey: CallSession.bubbleCornerKey).flatMap(Bubble.Corner.init(rawValue:)) ?? .topRight
    private(set) var isBubbleSideways = false

    private static let bubbleCornerKey = "CallSession.bubbleCorner"
    @ObservationIgnored let ownFeed: VideoFeed
    let phoneCamera = PhoneCamera()
    @ObservationIgnored let traffic = Traffic()
    @ObservationIgnored let videoStatistics = VideoStatistics()
    @ObservationIgnored private(set) var audioStatus = CallAudio.Status()
    @ObservationIgnored private(set) var audioSource = 0

    @ObservationIgnored private var settings = CallSettings.saved
    @ObservationIgnored let telegram: TelegramService
    @ObservationIgnored private let engine = NTGCallEngine()
    /// ntgcalls waits for its own threads when something changes, sometimes for long. So it is never called from the main
    /// thread, and always in this order.
    @ObservationIgnored private let engineQueue = DispatchQueue(label: "call-engine", qos: .userInitiated)
    @ObservationIgnored private let audio = CallAudio()
    @ObservationIgnored private let feeds = FeedTable()
    @ObservationIgnored private let videoGate = VideoGate()
    @ObservationIgnored private let mixer = CameraMixer()
    /// With two cameras, the iPhone's is the large one.
    @ObservationIgnored private var isPhoneLarge = false
    /// Videos of the others that ntgcalls knows about, or is just being told about.
    @ObservationIgnored private var endpoints: Set<String> = []
    @ObservationIgnored private var connectionState: NTGConnectionState = .connecting
    @ObservationIgnored private var isSendingVideo = false
    @ObservationIgnored private var sentFormat: VideoFormat?
    /// What Telegram has been told about our video.
    @ObservationIgnored private var isVideoAnnounced = false
    @ObservationIgnored private var isRejoining = false
    /// The glasses could not send their microphone with the video. Until they are turned on again, the one for calls takes over.
    @ObservationIgnored private var hasStreamSoundFailed = false
    @ObservationIgnored private var mustUnmuteForGlasses = false
    /// Nobody pressed the microphone button since the glasses turned the microphone on.
    @ObservationIgnored private var wasUnmutedByGlasses = false

    init(call: CallInfo, telegram: TelegramService, glasses: GlassesCamera) {
        self.call = call
        self.telegram = telegram
        self.glasses = glasses

        let engine = self.engine
        let audio = self.audio
        let feeds = self.feeds
        let traffic = self.traffic
        let videoGate = self.videoGate
        let videoStatistics = self.videoStatistics
        let mixer = self.mixer
        let ownFeed = VideoFeed(shownHandler: {
            videoStatistics.countShown()
        })
        self.ownFeed = ownFeed

        // The app hands in sound and pictures itself, so ntgcalls neither has nor needs devices of its own.
        let harmless = ["No STUN server configured", "Unable to set playout device", "Failed to initialize recording"]
        NTGCallEngine.setLogHandler { line in
            if harmless.contains(where: { line.contains($0) }) {
                return
            }
            // What the encoder and the decoders report every few seconds. The encoder's goes into the video line of the log.
            if line.hasPrefix("video_report.cpp") {
                if let start = line.range(of: "Sending ") {
                    videoStatistics.note(encoder: String(line[start.lowerBound...]))
                }
                return
            }
            // ntgcalls' own files end in .cpp. Of WebRTC, only warnings and errors get here.
            let words = ["fail", "error", "unable", "invalid", "timeout"]
            let isTrouble = !line.contains(".cpp:") || words.contains { line.localizedCaseInsensitiveContains($0) }
            CallLog.shared.write(.technical, line, level: isTrouble ? .warning : .info)
        }
        engine.audioHandler = { samples in
            traffic.countReceived()
            audio.play(samples)
        }
        engine.videoHandler = { source, pixelBuffer, rotation in
            feeds[source]?.show(pixelBuffer, rotation: rotation)
        }
        engine.connectionHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                self?.handle(state)
            }
        }
        audio.captureHandler = { samples in
            do {
                try engine.sendAudio(samples)
                traffic.countSent()
            } catch {
                traffic.countRefused(error.localizedDescription)
            }
        }
        audio.statusHandler = { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else {
                    return
                }
                self.audioStatus = status
                if self.audioProblem != status.problem {
                    self.audioProblem = status.problem
                }
            }
        }

        audio.setRemovesStreamEcho(self.settings.removesEcho)
        audio.microphoneHandler = { [weak self] microphone in
            Task { @MainActor [weak self] in
                if let self, self.microphone != microphone {
                    self.microphone = microphone
                }
            }
        }
        glasses.soundHandler = { [weak self] in
            await self?.prepareGlassesSound()
        }
        glasses.microphoneHandler = { buffer in
            audio.receive(buffer)
        }
        glasses.microphoneFailureHandler = { [weak self] in
            self?.hasStreamSoundFailed = true
            self?.glasses.soundRate = nil
        }

        let sender = LatestPictureQueue(label: "glasses-to-call") { picture in
            let start = ProcessInfo.processInfo.systemUptime
            engine.sendVideo(picture.pixelBuffer)
            videoStatistics.countSent(seconds: ProcessInfo.processInfo.systemUptime - start)
            traffic.countPicture()
        }
        // Has to return quickly: the glasses' software may wait for it before it delivers the next picture.
        mixer.handler = { pixelBuffer in
            ownFeed.show(pixelBuffer)
            if videoGate.isOpen, !sender.add(LatestPictureQueue.Picture(pixelBuffer: pixelBuffer, rotation: 0)) {
                videoStatistics.countSkipped()
            }
        }
        mixer.bubbleHandler = { [weak self] isSideways in
            Task { @MainActor [weak self] in
                self?.isBubbleSideways = isSideways
            }
        }
        glasses.frameHandler = { pixelBuffer, time in
            if mixer.isLarge(.glasses) {
                videoStatistics.countArrival(pixelBuffer, takenAt: time)
            }
            mixer.add(pixelBuffer, from: .glasses)
        }
        self.phoneCamera.frameHandler = { pixelBuffer, time in
            if mixer.isLarge(.phone) {
                videoStatistics.countArrival(pixelBuffer, takenAt: time)
            }
            mixer.add(pixelBuffer, from: .phone)
        }
        telegram.callHandler = { [weak self] id, state in
            if id == call.groupCallId {
                self?.handle(state)
            }
        }
        telegram.participantHandler = { [weak self] id, participant in
            if id == call.groupCallId {
                self?.handle(participant)
            }
        }
        glasses.size = self.settings.size
        glasses.soundRate = self.glassesSoundRate
        self.setUpMixer()
        mixer.putBubble(in: self.bubbleCorner)
        let bitrate = self.settings.soundBitrate.rawValue
        let receivedHeight = self.settings.receivedVideoHeight
        self.engineQueue.async {
            try? engine.setSoundBitrate(bitrate)
            engine.setReceivedVideoHeight(receivedHeight)
        }
    }

    // MARK: - Joining and leaving

    func join() async {
        do {
            CallLog.shared.write(.call, "Joining a video chat.")
            guard await AVAudioApplication.requestRecordPermission() else {
                throw CallError(errorDescription: "Allow the microphone in Settings > Privacy & Security > Microphone to join calls.")
            }
            let state = try await self.telegram.callState(self.call.groupCallId)
            guard state.isActive else {
                throw CallError(errorDescription: "This video chat is over.")
            }
            self.follow(state)
            guard !state.isBroadcast else {
                throw CallError(errorDescription: "This is a live stream. Only its host can send video.")
            }

            let payload = try await self.onEngine { try $0.createCall() }
            try await self.connect(payload: payload)
            guard !self.hasEnded else {
                return
            }
            self.audio.start()
            UIApplication.shared.isIdleTimerDisabled = !self.isLowPower

            guard try await self.waitForConnection() else {
                throw CallError(errorDescription: "The connection to the call could not be made.")
            }
            guard self.phase == .joining else {
                return
            }
            self.phase = .connected
            CallLog.shared.write(.call, "Connected to the video chat.")
            await self.telegram.loadParticipants(self.call.groupCallId)
        } catch {
            await self.end(error.localizedDescription)
        }
    }

    func leave() async {
        await self.end(nil)
    }

    private var hasEnded: Bool {
        if case .ended = self.phase {
            return true
        }
        return false
    }

    private func onEngine<Value>(_ body: @escaping (NTGCallEngine) throws -> Value) async throws -> Value {
        let engine = self.engine
        return try await withCheckedThrowingContinuation { continuation in
            self.engineQueue.async {
                continuation.resume(with: Result { try body(engine) })
            }
        }
    }

    private func connect(payload: String) async throws {
        guard !self.hasEnded else {
            return
        }
        self.connectionState = .connecting
        guard
            let json = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
            let audioSource = (json["ssrc"] as? NSNumber)?.intValue
        else {
            throw CallError(errorDescription: "ntgcalls sent an unexpected answer.")
        }
        self.audioSource = audioSource
        let response = try await self.telegram.join(self.call.groupCallId, payload: payload, audioSource: audioSource, isMuted: self.isMuted, isVideoEnabled: self.isSendingVideo)
        self.isVideoAnnounced = self.isSendingVideo
        guard !self.hasEnded else {
            // We left while Telegram was still letting us in.
            await self.telegram.leave(self.call.groupCallId)
            return
        }
        if let answer = try? JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any], answer["stream"] != nil {
            throw CallError(errorDescription: "This video chat is so large that you can only listen. Ask an admin to let you speak.")
        }
        let isMuted = self.isMuted
        try await self.onEngine {
            try $0.connect(response: response)
            $0.setMuted(isMuted)
        }
    }

    private func waitForConnection() async throws -> Bool {
        for _ in 0 ..< 150 {
            if self.hasEnded {
                return false
            }
            switch self.connectionState {
            case .connected:
                return true
            case .failed, .timeout, .closed:
                return false
            default:
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        return false
    }

    private func end(_ reason: String?) async {
        guard !self.hasEnded else {
            return
        }
        CallLog.shared.write(.call, reason.map { "The call ended: \($0)" } ?? "You left the call.", level: reason == nil ? .info : .warning)
        self.phase = .ended(reason)
        self.isCameraOn = false
        self.videoGate.isOpen = false
        self.videoStatistics.stop()
        self.phoneCamera.stop()
        self.phoneCamera.frameHandler = nil
        self.glasses.stop()
        self.glasses.frameHandler = nil
        self.glasses.soundHandler = nil
        self.glasses.microphoneHandler = nil
        self.glasses.microphoneFailureHandler = nil
        self.telegram.callHandler = nil
        self.telegram.participantHandler = nil
        self.audio.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        try? await self.onEngine { $0.stop() }
        await self.telegram.leave(self.call.groupCallId)
    }

    // MARK: - Controls

    func toggleMute() async {
        guard self.participants.values.contains(where: { $0.isMe }) else {
            self.problem = "Telegram has not put you in the call's list yet. Try again in a moment."
            return
        }
        if self.isMutedByAdmin {
            self.problem = "An admin has muted you. Ask them to let you speak."
            return
        }
        self.wasUnmutedByGlasses = false
        self.mustUnmuteForGlasses = false
        do {
            try await self.setMuted(!self.isMuted)
        } catch {
            self.problem = error.localizedDescription
        }
    }

    private func setMuted(_ isMuted: Bool) async throws {
        guard let me = self.participants.values.first(where: { $0.isMe }) else {
            throw CallError(errorDescription: "Telegram has not put you in the call's list yet.")
        }
        try await self.telegram.setMuted(self.call.groupCallId, participantId: me.id, isMuted)
        try await self.onEngine { $0.setMuted(isMuted) }
        self.isMuted = isMuted
    }

    /// Runs each time before the glasses begin to film, also after an interruption.
    private func prepareGlassesSound() async {
        guard self.isCameraOn, self.cameraSource.usesGlasses else {
            return
        }
        if self.microphone != self.glassesSound {
            self.microphone = await self.audio.use(self.glassesSound)
            if self.microphone == .bluetooth {
                // Meta's advice: give the connection time to settle.
                try? await Task.sleep(for: .seconds(2))
            }
        }
        // Not the iPhone's microphone: it would be on without anybody asking for it.
        guard self.mustUnmuteForGlasses, self.isCameraOn, self.microphone == .bluetooth || self.microphone == .stream else {
            return
        }
        self.mustUnmuteForGlasses = false
        if self.isMuted, !self.isMutedByAdmin {
            do {
                try await self.setMuted(false)
                self.wasUnmutedByGlasses = true
                CallLog.shared.write(.sound, "The glasses' microphone is on.")
            } catch {
                CallLog.shared.write(.sound, "The glasses' microphone could not be turned on: \(error.localizedDescription)", level: .warning)
            }
        }
    }

    private func leaveGlassesSound(mutes: Bool) async {
        self.mustUnmuteForGlasses = false
        if mutes, self.wasUnmutedByGlasses, !self.isMuted {
            // Otherwise the iPhone's microphone would be on without anybody asking for it.
            try? await self.setMuted(true)
        }
        self.wasUnmutedByGlasses = false
        if self.microphone != .phone {
            self.microphone = await self.audio.use(.phone)
        }
    }

    private var glassesSound: CallAudio.Microphone {
        return self.settings.sound == .stream && self.hasStreamSoundFailed ? .bluetooth : self.settings.sound
    }

    /// nil when the video comes without sound.
    private var glassesSoundRate: GlassesCamera.SoundRate? {
        return self.glassesSound == .stream ? self.settings.soundRate : nil
    }

    /// Takes over what was changed on the settings screen during the call. The glasses take a new size or sound only when
    /// their video starts, so it starts again.
    func applySettings() async {
        let previous = self.settings
        self.settings = CallSettings.saved
        guard self.settings != previous, !self.hasEnded else {
            return
        }
        CallLog.shared.write(.app, "Settings changed: low power mode \(self.settings.isLowPower ? "on" : "off"), \(self.settings.camera.title), \(self.settings.size.rawValue) video, \(self.settings.sound.rawValue) sound, \(self.settings.soundRate.rawValue) Hz, echo removal \(self.settings.removesEcho ? "on" : "off"), up to \(self.settings.soundBitrate.rawValue / 1000) kbps to Telegram.")
        if self.settings.soundBitrate != previous.soundBitrate {
            let bitrate = self.settings.soundBitrate.rawValue
            do {
                try await self.onEngine { try $0.setSoundBitrate(bitrate) }
            } catch {
                CallLog.shared.write(.sound, "The bitrate of the sound could not be changed: \(error.localizedDescription)", level: .warning)
            }
        }
        if self.settings.removesEcho != previous.removesEcho {
            self.audio.setRemovesStreamEcho(self.settings.removesEcho)
            if self.microphone == .stream, self.settings.sound == .stream {
                self.microphone = await self.audio.use(.stream)
            }
        }
        if self.settings.isLowPower != previous.isLowPower {
            self.isLowPower = self.settings.isLowPower
            UIApplication.shared.isIdleTimerDisabled = !self.isLowPower
            let receivedHeight = self.settings.receivedVideoHeight
            try? await self.onEngine { $0.setReceivedVideoHeight(receivedHeight) }
            self.setUpMixer()
            if self.isCameraOn, let position = self.cameraSource.phonePosition {
                self.phoneCamera.start(position, isLowPower: self.isLowPower)
            }
        }
        if self.settings.size != previous.size || self.settings.sound != previous.sound || self.settings.soundRate != previous.soundRate {
            self.hasStreamSoundFailed = false
            self.glasses.size = self.settings.size
            self.glasses.soundRate = self.glassesSoundRate
            if self.isCameraOn, self.cameraSource.usesGlasses {
                // prepareGlassesSound changes the microphone before the glasses film again.
                self.glasses.start()
            }
        }
        if self.settings.camera != self.cameraSource {
            await self.choose(self.settings.camera)
        }
        await self.updateSending()
    }

    // MARK: - Our video

    /// Changes to this camera, unless it needs glasses that are not connected: then `missingGlasses` is set and everything
    /// stays as it is. `isSure` tries it all the same.
    func choose(_ source: CameraSource, turnsOn: Bool = false, isSure: Bool = false) async {
        let startsGlasses = source.usesGlasses && (self.isCameraOn ? !self.cameraSource.usesGlasses : turnsOn)
        if startsGlasses, !isSure, !(await self.glasses.canStart()) {
            guard !self.hasEnded else {
                return
            }
            CallLog.shared.write(.glasses, "The glasses are not connected, so the camera stays as it is.", level: .warning)
            // The settings screen may have saved it already.
            self.save(self.cameraSource)
            self.missingGlasses = source
            return
        }
        guard !self.hasEnded else {
            return
        }
        await self.use(source)
        if turnsOn, !self.isCameraOn {
            await self.toggleCamera(isSure: true)
        }
    }

    func toggleCamera(isSure: Bool = false) async {
        if !self.isCameraOn, !isSure {
            await self.choose(self.cameraSource, turnsOn: true)
        } else if self.isCameraOn {
            CallLog.shared.write(.video, "You turned the camera off.")
            self.isCameraOn = false
            self.phoneCamera.stop()
            self.glasses.stop()
            self.videoStatistics.stop()
            await self.setSendingVideo(false)
            if self.cameraSource.usesGlasses {
                await self.leaveGlassesSound(mutes: true)
            }
        } else {
            CallLog.shared.write(.video, "You turned the camera on: \(self.cameraSource.title).")
            self.isCameraOn = true
            self.setUpMixer()
            self.videoStatistics.start()
            if self.cameraSource.usesGlasses {
                self.startGlasses()
            }
            if let position = self.cameraSource.phonePosition {
                self.phoneCamera.start(position, isLowPower: self.isLowPower)
            }
        }
    }

    private func startGlasses() {
        self.mustUnmuteForGlasses = true
        self.hasStreamSoundFailed = false
        self.glasses.soundRate = self.glassesSoundRate
        self.glasses.start()
    }

    /// Also for the next call. Does not turn the camera on.
    private func use(_ source: CameraSource) async {
        let previous = self.cameraSource
        self.cameraSource = source
        self.save(source)
        self.setUpMixer()
        guard self.isCameraOn, source != previous else {
            return
        }
        CallLog.shared.write(.video, "The camera is now: \(source.title).")
        if source.phonePosition != previous.phonePosition {
            if let position = source.phonePosition {
                self.phoneCamera.start(position, isLowPower: self.isLowPower)
            } else {
                self.phoneCamera.stop()
            }
        }
        if source.usesGlasses, !previous.usesGlasses {
            self.startGlasses()
        } else if !source.usesGlasses, previous.usesGlasses {
            self.glasses.stop()
            // Whoever was talking goes on talking, now into the iPhone.
            await self.leaveGlassesSound(mutes: false)
        }
        await self.updateSending()
    }

    private func save(_ source: CameraSource) {
        self.settings.camera = source
        UserDefaults.standard.set(source.rawValue, forKey: CallSettings.cameraKey)
    }

    /// Runs while the call is on the screen. With two cameras, the iPhone's goes on alone when the glasses are gone.
    func watchGlasses() async {
        var hasFilmed = false
        var goneSince: Double?
        var stuckSince: Double?
        while !Task.isCancelled, !self.hasEnded {
            let now = ProcessInfo.processInfo.systemUptime
            if self.isCameraOn, self.cameraSource.isDouble {
                let state = self.glasses.state
                let isGone = self.glasses.isLinked && !self.glasses.isInReach
                goneSince = isGone ? goneSince ?? now : nil
                var isStuck = false
                if state == .streaming {
                    hasFilmed = true
                } else if case .connecting = state {
                    // In the background they cannot start again, however long it takes.
                    isStuck = hasFilmed && UIApplication.shared.applicationState != .background
                }
                stuckSince = isStuck ? stuckSince ?? now : nil

                // Longer at first: someone may be putting them on.
                if case let .failed(text) = state {
                    await self.leaveGlasses(text)
                } else if let goneSince, now - goneSince >= (hasFilmed ? 3 : 20) {
                    await self.leaveGlasses("Your glasses are disconnected.")
                } else if let stuckSince, now - stuckSince >= 15 {
                    await self.leaveGlasses("Your glasses stopped sending video.")
                }
            } else {
                hasFilmed = false
                goneSince = nil
                stuckSince = nil
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func leaveGlasses(_ reason: String) async {
        CallLog.shared.write(.glasses, "Going on with the iPhone's camera alone: \(reason)", level: .warning)
        await self.use(self.cameraSource.phonePosition == .front ? .front : .back)
        let notice = "\(reason) Now using the iPhone's camera."
        self.cameraNotice = notice
        Task {
            try? await Task.sleep(for: .seconds(6))
            if self.cameraNotice == notice {
                self.cameraNotice = nil
            }
        }
    }

    // MARK: - The small picture of two cameras

    var showsBubble: Bool {
        return self.isCameraOn && self.cameraSource.isDouble && self.glasses.state == .streaming && self.phoneCamera.state == .running
    }

    /// While a finger moves it. The others see it move, too.
    func holdBubble(at center: CGPoint) {
        self.mixer.holdBubble(at: center)
    }

    /// Also for the next call.
    func putBubble(in corner: Bubble.Corner) {
        self.mixer.putBubble(in: corner)
        if self.bubbleCorner != corner {
            self.bubbleCorner = corner
            UserDefaults.standard.set(corner.rawValue, forKey: Self.bubbleCornerKey)
        }
    }

    func swapCameras() {
        self.isPhoneLarge.toggle()
        self.setUpMixer()
    }

    private func setUpMixer() {
        let source = self.cameraSource
        if source.isDouble {
            self.mixer.show(large: self.isPhoneLarge ? .phone : .glasses, small: self.isPhoneLarge ? .glasses : .phone, isLowPower: self.isLowPower)
        } else {
            self.mixer.show(large: source.usesGlasses ? .glasses : .phone, small: nil, isLowPower: self.isLowPower)
        }
        self.ownFeed.setMirrored(source == .front)
    }

    /// What to say in place of our picture, or nil when there is one.
    var cameraMessage: String? {
        if self.cameraSource.phonePosition != nil {
            switch self.phoneCamera.state {
            case .running:
                return nil
            case let .failed(text):
                return text
            case .paused:
                return "The iPhone's camera pauses while you are in another app."
            case .off, .starting:
                return self.cameraSource.usesGlasses ? self.glasses.state.message : "Starting the camera…"
            }
        }
        return self.glasses.state.message
    }

    var ownTitle: String {
        // The iPhone's picture is there already, so there is no room for this in the middle.
        if self.cameraSource.isDouble, self.cameraMessage == nil, let message = self.glasses.state.message {
            return "You. \(message)"
        }
        return "You, \(self.cameraSource.title)"
    }

    /// The others see our video from the first picture on. Short gaps do not switch it off: every switch makes ntgcalls and
    /// Telegram set up the video again.
    func updateSending() async {
        guard self.isCameraOn else {
            await self.setSendingVideo(false)
            return
        }
        if self.cameraSource.phonePosition != nil, self.phoneCamera.state == .running {
            await self.setSendingVideo(true)
            return
        }
        if self.cameraSource.usesGlasses {
            switch self.glasses.state {
            case .streaming:
                await self.setSendingVideo(true)
            case .failed, .off:
                await self.setSendingVideo(false)
            case .connecting, .paused:
                break
            }
        } else {
            switch self.phoneCamera.state {
            case .running, .starting:
                break
            case .off, .paused, .failed:
                await self.setSendingVideo(false)
            }
        }
    }

    /// The most that can come. ntgcalls takes the pictures as they are, but the bitrate depends on this.
    private struct VideoFormat: Equatable {
        let width: Int
        let height: Int
        let rate: Int
    }

    private var videoFormat: VideoFormat {
        let rate = self.isLowPower ? 15 : 30
        if self.cameraSource.phonePosition != nil {
            return VideoFormat(width: 720, height: 1280, rate: rate)
        }
        return VideoFormat(width: GlassesCamera.Size.sharp.width, height: GlassesCamera.Size.sharp.height, rate: rate)
    }

    private func setSendingVideo(_ isEnabled: Bool) async {
        let format = isEnabled ? self.videoFormat : nil
        guard self.phase == .connected || self.phase == .reconnecting, self.isSendingVideo != isEnabled || self.sentFormat != format else {
            return
        }
        self.isSendingVideo = isEnabled
        self.sentFormat = format
        self.videoGate.isOpen = false
        do {
            try await self.onEngine {
                try $0.setVideo(enabled: isEnabled, width: format?.width ?? 0, height: format?.height ?? 0, framesPerSecond: format?.rate ?? 0)
            }
            // Pressed again in the meantime?
            guard self.isSendingVideo == isEnabled, self.sentFormat == format else {
                return
            }
            self.videoGate.isOpen = isEnabled
            guard self.isVideoAnnounced != isEnabled else {
                return
            }
            try await self.telegram.setVideoEnabled(self.call.groupCallId, isEnabled)
            self.isVideoAnnounced = isEnabled
            CallLog.shared.write(.video, isEnabled ? "The others can see your video now." : "Your video is off for the others.")
        } catch {
            self.isSendingVideo = false
            self.sentFormat = nil
            self.videoGate.isOpen = false
            if !self.hasEnded {
                CallLog.shared.write(.video, "The video could not be sent: \(error.localizedDescription)", level: .error)
                self.problem = "The video could not be sent: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - The others

    /// Those Telegram puts first are first, but nobody comes before us.
    var sortedParticipants: [Participant] {
        return self.participants.values.sorted { lhs, rhs in
            if lhs.isMe != rhs.isMe {
                return lhs.isMe
            }
            return lhs.order == rhs.order ? lhs.id < rhs.id : lhs.order > rhs.order
        }
    }

    func loadAllParticipants() async {
        await self.telegram.loadAllParticipants(self.call.groupCallId)
    }

    /// Only here and only for now, while someone moves the slider.
    func preview(volume: Int, of participant: Participant) {
        self.setLocalVolume(participant.isMutedForMe ? 0 : volume, of: participant)
    }

    func setVolume(_ volume: Int, of participant: Participant) async {
        do {
            try await self.telegram.setVolume(self.call.groupCallId, participantId: participant.id, volume)
        } catch {
            self.setLocalVolume(participant.isMutedForMe ? 0 : participant.volume, of: participant)
            self.problem = "The volume could not be changed: \(error.localizedDescription)"
        }
    }

    /// For everyone if we manage the call, otherwise for us.
    func setMuted(_ isMuted: Bool, _ participant: Participant) async {
        do {
            try await self.telegram.setMuted(self.call.groupCallId, participantId: participant.id, isMuted)
        } catch {
            self.problem = "That did not work: \(error.localizedDescription)"
        }
    }

    /// Telegram only remembers the volume and leaves it to the app to act on it.
    private func setLocalVolume(_ volume: Int, of participant: Participant) {
        for source in [participant.audioSource, participant.screenAudioSource] where source != 0 {
            // Telegram counts these with a sign, ntgcalls without.
            self.engine.setVolume(Float(volume) / 100, source: UInt32(truncatingIfNeeded: source))
        }
    }

    /// Runs while the call is on the screen. Telegram does not say who is speaking; it has to be heard.
    func watchSpeakers() async {
        while !Task.isCancelled, !self.hasEnded {
            let sources = Set(self.engine.speakingSources.map(\.uint32Value))
            var speakers: Set<Int64> = []
            for participant in self.participants.values {
                if participant.isMe {
                    if !self.isMuted, self.audioStatus.level > 0.05 {
                        speakers.insert(participant.id)
                    }
                } else if sources.contains(UInt32(truncatingIfNeeded: participant.audioSource)) {
                    speakers.insert(participant.id)
                }
            }
            if self.speakers != speakers {
                self.speakers = speakers
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    // MARK: - News from the call

    private func handle(_ state: NTGConnectionState) {
        self.connectionState = state
        guard self.phase == .connected || self.phase == .reconnecting, !self.isRejoining else {
            return
        }
        switch state {
        case .connecting:
            CallLog.shared.write(.call, "The connection to the call was interrupted. Reconnecting.", level: .warning)
            self.phase = .reconnecting
        case .connected:
            if self.phase == .reconnecting {
                CallLog.shared.write(.call, "The connection to the call is back.")
            }
            self.phase = .connected
        default:
            Task {
                await self.end("The connection to the call was lost.")
            }
        }
    }

    private func follow(_ state: CallState) {
        if self.participantCount != state.participantCount {
            self.participantCount = state.participantCount
        }
        if self.hasEveryParticipant != state.allParticipantsLoaded {
            self.hasEveryParticipant = state.allParticipantsLoaded
        }
        if self.canManage != state.canBeManaged {
            self.canManage = state.canBeManaged
        }
    }

    private func handle(_ state: CallState) {
        self.follow(state)
        if !state.isActive {
            Task {
                await self.end("The video chat is over.")
            }
        } else if state.needsRejoin, self.phase == .connected || self.phase == .reconnecting, !self.isRejoining {
            Task {
                await self.rejoin()
            }
        }
    }

    /// Telegram drops people who were out of reach for a while.
    private func rejoin() async {
        CallLog.shared.write(.call, "Telegram dropped you from the call. Joining again.", level: .warning)
        self.isRejoining = true
        self.phase = .reconnecting
        defer {
            self.isRejoining = false
        }
        do {
            let payload = try await self.onEngine { try $0.rejoin() }
            try await self.connect(payload: payload)
            guard try await self.waitForConnection() else {
                throw CallError(errorDescription: "The connection to the call was lost.")
            }
            self.phase = .connected
            let participants = Array(self.participants.values)
            self.removePictures(Array(self.endpoints))
            participants.forEach(self.updatePictures)
        } catch {
            await self.end(error.localizedDescription)
        }
    }

    private func handle(_ participant: Participant) {
        let previous = self.participants[participant.id]
        if participant.hasLeft {
            self.participants[participant.id] = nil
            if let previous, !previous.isMe {
                self.setLocalVolume(100, of: previous)
            }
            self.removePictures([previous?.camera, previous?.screen].compactMap { $0?.endpoint })
            return
        }
        guard previous != participant else {
            return
        }
        self.participants[participant.id] = participant
        if participant.isMe {
            self.follow(participant, previous: previous)
        } else {
            self.setLocalVolume(participant.isMutedForMe ? 0 : participant.volume, of: participant)
            self.removePictures([previous?.camera, previous?.screen].compactMap { $0?.endpoint }.filter {
                $0 != participant.camera?.endpoint && $0 != participant.screen?.endpoint
            })
            self.updatePictures(participant)
        }
        if self.names[participant.id] == nil {
            self.names[participant.id] = ""
            Task {
                self.names[participant.id] = await self.telegram.name(of: participant.id)
            }
        }
    }

    /// Telegram has the last word on whether we are muted.
    private func follow(_ me: Participant, previous: Participant?) {
        if previous?.isMuted != me.isMuted || previous?.canUnmuteSelf != me.canUnmuteSelf || previous?.audioSource != me.audioSource {
            let state = !me.isMuted ? "may speak" : (me.canUnmuteSelf ? "are muted" : "were muted by an admin")
            CallLog.shared.write(.telegram, "You \(state).", level: me.isMuted && !me.canUnmuteSelf ? .warning : .info)
            if me.audioSource != self.audioSource {
                CallLog.shared.write(.telegram, "Telegram expects your sound under another number than ntgcalls sends it.", level: .warning)
            }
        }
        self.isMutedByAdmin = me.isMuted && !me.canUnmuteSelf
        if self.isMuted != me.isMuted {
            let isMuted = me.isMuted
            self.isMuted = isMuted
            let engine = self.engine
            self.engineQueue.async {
                engine.setMuted(isMuted)
            }
        }
    }

    private func updatePictures(_ participant: Participant) {
        guard !participant.isMe else {
            return
        }
        for case let (video?, isScreen) in [(participant.camera, false), (participant.screen, true)] where !self.endpoints.contains(video.endpoint) {
            self.endpoints.insert(video.endpoint)
            let engine = self.engine
            let feeds = self.feeds
            let feed = VideoFeed()
            let picture = RemotePicture(id: video.endpoint, participantId: participant.id, isScreen: isScreen, feed: feed)
            let groups = video.groups.map { group in
                NTGSourceGroup(semantics: group.semantics, sources: group.sources.map { NSNumber(value: $0) })
            }
            self.engineQueue.async {
                let source = engine.addIncomingVideo(user: participant.id, endpoint: video.endpoint, groups: groups)
                if source != 0 {
                    feeds[source] = feed
                }
                Task { @MainActor [weak self] in
                    self?.show(picture, isReceived: source != 0)
                }
            }
        }
    }

    private func show(_ picture: RemotePicture, isReceived: Bool) {
        guard self.endpoints.contains(picture.id) else {
            // Switched off again in the meantime.
            return
        }
        guard isReceived else {
            CallLog.shared.write(.video, "The video of someone in the call could not be received.", level: .warning)
            self.endpoints.remove(picture.id)
            return
        }
        self.pictures.removeAll { $0.id == picture.id }
        self.pictures.append(picture)
    }

    private func removePictures(_ endpoints: [String]) {
        for endpoint in endpoints where self.endpoints.remove(endpoint) != nil {
            let engine = self.engine
            self.engineQueue.async {
                engine.removeIncomingVideo(endpoint: endpoint)
            }
        }
        for picture in self.pictures where endpoints.contains(picture.id) {
            self.feeds.remove(picture.feed)
        }
        if self.pictures.contains(where: { endpoints.contains($0.id) }) {
            self.pictures.removeAll { endpoints.contains($0.id) }
        }
    }
}

/// Counts what passes between the app and ntgcalls.
final class Traffic: @unchecked Sendable {
    struct Reading {
        var sent = 0
        var refused = 0
        var received = 0
        var pictures = 0
        var error: String?
    }

    private let lock = NSLock()
    private var reading = Reading()

    func countSent() {
        self.lock.withLock { self.reading.sent += 1 }
    }

    func countRefused(_ error: String) {
        let isNew = self.lock.withLock {
            let isNew = self.reading.error != error
            self.reading.refused += 1
            self.reading.error = error
            return isNew
        }
        if isNew {
            CallLog.shared.write(.sound, "ntgcalls does not take your sound: \(error)", level: .warning)
        }
    }

    func countReceived() {
        self.lock.withLock { self.reading.received += 1 }
    }

    func countPicture() {
        self.lock.withLock { self.reading.pictures += 1 }
    }

    func read() -> Reading {
        return self.lock.withLock { self.reading }
    }
}

/// Whether ntgcalls takes pictures at the moment.
private final class VideoGate: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isOpen: Bool {
        get {
            return self.lock.withLock { self.value }
        }
        set {
            self.lock.withLock { self.value = newValue }
        }
    }
}

/// Which feed belongs to which source number. Pictures arrive on ntgcalls' threads.
private final class FeedTable: @unchecked Sendable {
    private let lock = NSLock()
    private var feeds: [UInt32: VideoFeed] = [:]

    subscript(source: UInt32) -> VideoFeed? {
        get {
            return self.lock.withLock { self.feeds[source] }
        }
        set {
            self.lock.withLock { self.feeds[source] = newValue }
        }
    }

    func remove(_ feed: VideoFeed) {
        self.lock.withLock {
            self.feeds = self.feeds.filter { $0.value !== feed }
        }
    }
}
