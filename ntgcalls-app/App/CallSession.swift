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
    private(set) var isMuted = false
    /// Telegram does not let us speak until an admin allows it.
    private(set) var isMutedByAdmin = false
    private(set) var microphone: CallAudio.Microphone = .phone
    private(set) var audioStatus = CallAudio.Status()
    /// The glasses are wanted. Whether pictures are arriving is in `glasses.state`.
    private(set) var isCameraOn = false
    private(set) var participants: [Int64: Participant] = [:]
    private(set) var names: [Int64: String] = [:]
    private(set) var pictures: [RemotePicture] = []
    var problem: String?

    @ObservationIgnored let glassesFeed = VideoFeed()
    @ObservationIgnored let traffic = Traffic()
    @ObservationIgnored private(set) var audioSource = 0

    @ObservationIgnored private let telegram: TelegramService
    @ObservationIgnored private let engine = NTGCallEngine()
    @ObservationIgnored private let audio = CallAudio()
    @ObservationIgnored private let feeds = FeedTable()
    @ObservationIgnored private var connectionState: NTGConnectionState = .connecting
    @ObservationIgnored private var isSendingVideo = false
    @ObservationIgnored private var isRejoining = false

    init(call: CallInfo, telegram: TelegramService, glasses: GlassesCamera) {
        self.call = call
        self.telegram = telegram
        self.glasses = glasses

        let engine = self.engine
        let audio = self.audio
        let feeds = self.feeds
        let glassesFeed = self.glassesFeed
        let traffic = self.traffic

        NTGCallEngine.setLogHandler { line in
            CallLog.shared.write("ntgcalls: \(line)")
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
            MainActor.assumeIsolated {
                self?.audioStatus = status
            }
        }
        glasses.frameHandler = { pixelBuffer in
            glassesFeed.show(pixelBuffer)
            engine.sendVideo(pixelBuffer)
            traffic.countPicture()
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
    }

    // MARK: - Joining and leaving

    func join() async {
        do {
            guard await AVAudioApplication.requestRecordPermission() else {
                throw CallError(errorDescription: "Allow the microphone in Settings > Privacy & Security > Microphone to join calls.")
            }
            let state = try await self.telegram.callState(self.call.groupCallId)
            guard state.isActive else {
                throw CallError(errorDescription: "This video chat is over.")
            }
            guard !state.isBroadcast else {
                throw CallError(errorDescription: "This is a live stream. Only its host can send video.")
            }

            try await self.connect(payload: self.engine.createCall())
            self.audio.start()
            UIApplication.shared.isIdleTimerDisabled = true

            guard try await self.waitForConnection() else {
                throw CallError(errorDescription: "The connection to the call could not be made.")
            }
            guard self.phase == .joining else {
                return
            }
            self.phase = .connected
            await self.telegram.loadParticipants(self.call.groupCallId)
        } catch {
            await self.end(error.localizedDescription)
        }
    }

    func leave() async {
        await self.end(nil)
    }

    private func connect(payload: String) async throws {
        self.connectionState = .connecting
        guard
            let json = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
            let audioSource = (json["ssrc"] as? NSNumber)?.intValue
        else {
            throw CallError(errorDescription: "ntgcalls sent an unexpected answer.")
        }
        self.audioSource = audioSource
        let response = try await self.telegram.join(self.call.groupCallId, payload: payload, audioSource: audioSource, isMuted: self.isMuted, isVideoEnabled: self.isSendingVideo)
        if let answer = try? JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any], answer["stream"] != nil {
            throw CallError(errorDescription: "This video chat is so large that you can only listen. Ask an admin to let you speak.")
        }
        try self.engine.connect(response: response)
    }

    private func waitForConnection() async throws -> Bool {
        for _ in 0 ..< 150 {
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
        if case .ended = self.phase {
            return
        }
        self.phase = .ended(reason)
        self.isCameraOn = false
        self.glasses.stop()
        self.glasses.frameHandler = nil
        self.telegram.callHandler = nil
        self.telegram.participantHandler = nil
        self.audio.stop()
        UIApplication.shared.isIdleTimerDisabled = false

        // Waits for ntgcalls' own threads, so not on this one.
        let engine = self.engine
        await Task.detached {
            engine.stop()
        }.value
        await self.telegram.leave(self.call.groupCallId)
    }

    // MARK: - Controls

    func toggleMute() async {
        guard let me = self.participants.values.first(where: { $0.isMe }) else {
            self.problem = "Telegram has not put you in the call's list yet. Try again in a moment."
            return
        }
        if self.isMutedByAdmin {
            self.problem = "An admin has muted you. Ask them to let you speak."
            return
        }
        let isMuted = !self.isMuted
        do {
            try await self.telegram.setMuted(self.call.groupCallId, participantId: me.id, isMuted)
            self.engine.setMuted(isMuted)
            self.isMuted = isMuted
        } catch {
            self.problem = error.localizedDescription
        }
    }

    func use(_ microphone: CallAudio.Microphone) async {
        self.microphone = microphone
        self.audio.use(microphone)
        if self.isCameraOn, microphone == .bluetooth {
            // Meta wants the headset connection to be ready before the camera starts.
            self.glasses.stop()
            try? await Task.sleep(for: .seconds(2))
            if self.isCameraOn, self.phase == .connected {
                self.glasses.start()
            }
        }
    }

    func toggleCamera() async {
        if self.isCameraOn {
            self.isCameraOn = false
            self.glasses.stop()
            await self.setSendingVideo(false)
        } else {
            self.isCameraOn = true
            self.glasses.start()
        }
    }

    /// The others see our video only while there are pictures, not while the glasses are still connecting.
    func glassesStateChanged() async {
        await self.setSendingVideo(self.isCameraOn && self.glasses.state == .streaming)
    }

    private func setSendingVideo(_ isEnabled: Bool) async {
        guard self.phase == .connected, self.isSendingVideo != isEnabled else {
            return
        }
        self.isSendingVideo = isEnabled
        do {
            try self.engine.setVideo(enabled: isEnabled, width: GlassesCamera.width, height: GlassesCamera.height, framesPerSecond: GlassesCamera.framesPerSecond)
            try await self.telegram.setVideoEnabled(self.call.groupCallId, isEnabled)
        } catch {
            self.isSendingVideo = false
            self.problem = "The video could not be sent: \(error.localizedDescription)"
        }
    }

    // MARK: - News from the call

    private func handle(_ state: NTGConnectionState) {
        CallLog.shared.write("call: connection state \(state.rawValue)")
        self.connectionState = state
        guard self.phase == .connected || self.phase == .reconnecting, !self.isRejoining else {
            return
        }
        switch state {
        case .connecting:
            self.phase = .reconnecting
        case .connected:
            self.phase = .connected
        default:
            Task {
                await self.end("The connection to the call was lost.")
            }
        }
    }

    private func handle(_ state: CallState) {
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
        self.isRejoining = true
        self.phase = .reconnecting
        defer {
            self.isRejoining = false
        }
        do {
            try await self.connect(payload: self.engine.rejoin())
            guard try await self.waitForConnection() else {
                throw CallError(errorDescription: "The connection to the call was lost.")
            }
            self.phase = .connected
            let participants = Array(self.participants.values)
            self.removePictures { _ in true }
            participants.forEach(self.updatePictures)
        } catch {
            await self.end(error.localizedDescription)
        }
    }

    private func handle(_ participant: Participant) {
        if participant.hasLeft {
            self.participants[participant.id] = nil
            self.removePictures { $0.participantId == participant.id }
            return
        }
        self.participants[participant.id] = participant
        if participant.isMe {
            self.follow(participant)
        }
        if self.names[participant.id] == nil {
            self.names[participant.id] = ""
            Task {
                self.names[participant.id] = await self.telegram.name(of: participant.id)
            }
        }
        self.updatePictures(participant)
    }

    /// Telegram has the last word on whether we are muted.
    private func follow(_ me: Participant) {
        CallLog.shared.write("telegram: muted \(me.isMuted), may unmute \(me.canUnmuteSelf), sound source matches \(me.audioSource == self.audioSource)")
        self.isMutedByAdmin = me.isMuted && !me.canUnmuteSelf
        if self.isMuted != me.isMuted {
            self.isMuted = me.isMuted
            self.engine.setMuted(me.isMuted)
        }
    }

    private func updatePictures(_ participant: Participant) {
        guard !participant.isMe else {
            return
        }
        let videos = [(participant.camera, false), (participant.screen, true)]
        let endpoints = Set(videos.compactMap { $0.0?.endpoint })
        self.removePictures { $0.participantId == participant.id && !endpoints.contains($0.id) }

        for case let (video?, isScreen) in videos where !self.pictures.contains(where: { $0.id == video.endpoint }) {
            let groups = video.groups.map { group in
                NTGSourceGroup(semantics: group.semantics, sources: group.sources.map { NSNumber(value: $0) })
            }
            let source = self.engine.addIncomingVideo(user: participant.id, endpoint: video.endpoint, groups: groups)
            if source != 0 {
                let feed = VideoFeed()
                self.feeds[source] = feed
                self.pictures.append(RemotePicture(id: video.endpoint, participantId: participant.id, isScreen: isScreen, feed: feed))
            }
        }
    }

    private func removePictures(where shouldRemove: (RemotePicture) -> Bool) {
        for picture in self.pictures where shouldRemove(picture) {
            self.engine.removeIncomingVideo(endpoint: picture.id)
            self.feeds.remove(picture.feed)
        }
        self.pictures.removeAll(where: shouldRemove)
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
            self.reading.refused += 1
            defer {
                self.reading.error = error
            }
            return self.reading.error != error
        }
        if isNew {
            CallLog.shared.write("ntgcalls refuses sound: \(error)")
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
