import AVFoundation
import Foundation
import NTGCalls
import os
import UIKit

/// The phone's side of the sound: microphone in, the others out. Both directions are 48 kHz, one channel, 16 bit, in
/// pieces of 10 ms, as ntgcalls wants it.
///
/// Works on a queue of its own: starting the sound can take a second, and connecting the glasses makes iOS change it
/// several times. The screen must not wait for that.
final class CallAudio: @unchecked Sendable {
    enum Microphone: String {
        case phone
        /// The phone's microphone, with the call in the glasses or another headset, in full quality.
        case phoneWithHeadset
        /// The glasses or another headset, as in a phone call: one voice, 16 kHz in both directions.
        case bluetooth
        /// The sound that comes with the glasses' video, handed in with `receive`. Has the call in the glasses in full quality.
        case stream

        fileprivate var name: String {
            switch self {
            case .phone:
                return "the iPhone's sound"
            case .phoneWithHeadset:
                return "the iPhone's microphone with the glasses' loudspeaker"
            case .bluetooth:
                return "the glasses' or headset's sound"
            case .stream:
                return "the microphone in the glasses' video"
            }
        }
    }

    struct Status: Equatable {
        var input = "none"
        var output = "none"
        var sampleRate = 0
        var removesEcho = false
        /// How late the others' voices come back from the glasses, in milliseconds. Begins with a guess of about 20. -1
        /// with the iPhone's own echo removal, which does not say.
        var echoDelay = -1
        /// How much of that echo is taken away, in decibels.
        var echoReduction = 0.0
        /// How many pieces of 10 ms the microphone has delivered.
        var pieces = 0
        /// The loudest recent sample, from 0 to 1.
        var level: Float = 0
        /// How much louder the voice is made.
        var gain: Float = 1
        /// How much sound the microphone delivers at a time, in milliseconds. It arrives late by as much.
        var delivery = 0
        /// What goes to Telegram and what may, in kilobits a second.
        var sentBitrate = 0
        var allowedBitrate = 0
        /// Holes in the others' sound since the call began, because it came too late.
        var gaps = 0
        /// How much of it is kept ready against that, in milliseconds.
        var reserve = 0
        var restarts = 0
        var problem: String?
    }

    static let sampleRate = 48_000.0
    static let bytesPerPiece = 960

    /// One for all calls, so that the end of one cannot switch off the sound of the next.
    private static let queue = DispatchQueue(label: "call-audio", qos: .userInitiated)

    /// Called on an audio thread.
    var captureHandler: ((Data) -> Void)?
    /// Called every second, on the queue above.
    var statusHandler: ((Status) -> Void)?
    /// Called with the microphone that is really in use, on the queue above.
    var microphoneHandler: ((Microphone) -> Void)?

    private let playback = SampleQueue()
    private let meter = SoundMeter()

    // Used on the queue only.
    private var engine = AVAudioEngine()
    private var observers: [NSObjectProtocol] = []
    private var watchdog: DispatchSourceTimer?
    private var status = Status()
    private var microphone: Microphone = .phone
    private var isRunning = false
    private var isInterrupted = false
    /// iOS does not let us have the sound now. It says so in the background when another app has it. Try again until it does.
    private var isWaitingForSound = false
    private var nextAttempt = 0.0
    private var isResumePlanned = false
    private var resumeTimes: [Double] = []
    private var inputFormat: AVAudioFormat?
    private var hasTap = false
    private var streamRecorder: Recorder?
    private var echoRemover: EchoRemover?
    private var loggedEchoDelay = -1
    private var removesStreamEcho = true
    private var hasLoggedDelivery = false
    private var lastSoundCount = SoundCount()
    private var lastLoggedSoundCount = SoundCount()
    private var lastRoute = ""
    private var secondsWithoutHeadset = 0
    private var wantsEchoRemoval = true
    private var piecesAtLastCheck = 0
    private var piecesAtStart = 0
    private var secondsWithoutSound = 0
    private var attempts = 0

    // MARK: - Start and stop

    func start() {
        Self.queue.async {
            self.isRunning = true
            self.observe()
            self.restart("the call begins")
            self.lastSoundCount = self.countSound()
            self.lastLoggedSoundCount = self.lastSoundCount
            let watchdog = DispatchSource.makeTimerSource(queue: Self.queue)
            watchdog.schedule(deadline: .now() + 1, repeating: 1)
            watchdog.setEventHandler { [weak self] in
                self?.check()
            }
            watchdog.resume()
            self.watchdog = watchdog
        }
    }

    func stop() {
        Self.queue.async {
            self.isRunning = false
            self.watchdog?.cancel()
            self.watchdog = nil
            self.observers.forEach(NotificationCenter.default.removeObserver)
            self.observers = []
            self.stopEngine()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    func play(_ samples: Data) {
        self.playback.write(samples)
    }

    /// Whether to take the others' voices out of the microphone in the glasses' video. Counts from the next start or `use`.
    func setRemovesStreamEcho(_ removesEcho: Bool) {
        Self.queue.async {
            self.removesStreamEcho = removesEcho
        }
    }

    /// Takes the sound that comes with the glasses' video. Can be called on any thread.
    func receive(_ buffer: AVAudioPCMBuffer) {
        let delivery = Delivery(buffer: buffer)
        Self.queue.async {
            guard self.isRunning, self.microphone == .stream else {
                return
            }
            let format = delivery.buffer.format
            if self.streamRecorder == nil || self.status.sampleRate != Int(format.sampleRate) {
                self.streamRecorder = self.makeRecorder(format)
                self.status.sampleRate = Int(format.sampleRate)
            }
            self.streamRecorder?.take(delivery.buffer)
        }
    }

    /// Nobody writes to the buffer any more once it is here.
    private struct Delivery: @unchecked Sendable {
        let buffer: AVAudioPCMBuffer
    }

    /// Returns the microphone that is in use afterwards: the phone's when no headset could be reached.
    @discardableResult
    func use(_ microphone: Microphone) async -> Microphone {
        return await withCheckedContinuation { continuation in
            Self.queue.async {
                if self.isRunning {
                    self.microphone = microphone
                    self.wantsEchoRemoval = true
                    self.attempts = 0
                    self.resumeTimes = []
                    self.restart("\(microphone.name) was chosen")
                }
                continuation.resume(returning: self.microphone)
            }
        }
    }

    // MARK: - Keeping it going

    private func observe() {
        self.observers = [
            // iOS stops the engine when the sound hardware changes. Turning on echo removal is such a change, too.
            self.on(.AVAudioEngineConfigurationChange) { audio, notification in
                if notification.object as? AVAudioEngine === audio.engine {
                    audio.planResume()
                }
            },
            self.on(AVAudioSession.routeChangeNotification) { audio, _ in
                let route = CallAudio.describeRoute()
                if audio.lastRoute != route {
                    audio.lastRoute = route
                    CallLog.shared.write(.sound, "iOS now uses \(route).")
                }
            },
            self.on(AVAudioSession.interruptionNotification) { audio, notification in
                let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                audio.isInterrupted = type == AVAudioSession.InterruptionType.began.rawValue
                if audio.isInterrupted {
                    // iOS does not always say when it is over.
                    audio.nextAttempt = ProcessInfo.processInfo.systemUptime + 4
                    CallLog.shared.write(.sound, "Something else took over the sound, for example a phone call.", level: .warning)
                } else {
                    audio.attempts = 0
                    audio.restart("the interruption is over")
                }
            },
            self.on(AVAudioSession.mediaServicesWereResetNotification) { audio, _ in
                audio.restart("iOS reset its sound system")
            },
            self.on(UIApplication.didBecomeActiveNotification) { audio, _ in
                if audio.isWaitingForSound || audio.isInterrupted || !audio.engine.isRunning {
                    audio.attempts = 0
                    audio.restart("the app is on the screen again")
                }
            },
        ]
    }

    private func on(_ name: Notification.Name, _ body: @escaping (CallAudio, Notification) -> Void) -> NSObjectProtocol {
        return NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] notification in
            Self.queue.async {
                if let self, self.isRunning {
                    body(self, notification)
                }
            }
        }
    }

    /// Changes come in bursts, above all when the glasses connect. Going on once after them is enough.
    private func planResume() {
        guard !self.isResumePlanned else {
            return
        }
        self.isResumePlanned = true
        Self.queue.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else {
                return
            }
            self.isResumePlanned = false
            if self.isRunning, !self.isInterrupted, !self.engine.isRunning {
                self.resume()
            }
        }
    }

    /// Lets the same engine go on. A new one would turn on echo removal again, which makes iOS stop the engine again, and so
    /// on for ever.
    private func resume() {
        let now = ProcessInfo.processInfo.systemUptime
        self.resumeTimes = self.resumeTimes.filter { now - $0 < 20 } + [now]
        guard self.resumeTimes.count <= 4 else {
            CallLog.shared.write(.sound, "iOS keeps stopping the sound. Trying without echo removal.", level: .warning)
            self.resumeTimes = []
            self.wantsEchoRemoval = false
            self.restart("iOS kept stopping it")
            return
        }
        if !self.hasTap || self.engine.inputNode.outputFormat(forBus: 0) == self.inputFormat {
            do {
                if self.engine.outputNode.outputFormat(forBus: 0).sampleRate > 0 {
                    self.engine.connect(self.engine.mainMixerNode, to: self.engine.outputNode, format: nil)
                }
                self.engine.prepare()
                try self.engine.start()
                CallLog.shared.write(.sound, "Sound goes on after iOS changed the sound hardware.")
                return
            } catch {
                CallLog.shared.write(.sound, "Sound could not go on: \(error.localizedDescription)", level: .warning)
            }
        }
        self.restart("the sound hardware changed")
    }

    /// iOS does not always say when the microphone has gone quiet, so look.
    private func check() {
        let reading = self.meter.read()
        self.secondsWithoutSound = reading.pieces == self.piecesAtLastCheck ? self.secondsWithoutSound + 1 : 0
        self.piecesAtLastCheck = reading.pieces

        if self.isWaitingForSound || self.isInterrupted, ProcessInfo.processInfo.systemUptime >= self.nextAttempt {
            self.nextAttempt = ProcessInfo.processInfo.systemUptime + 3
            self.restart("the sound may be free again")
        }

        if self.microphone == .bluetooth, !self.isInterrupted, !self.isWaitingForSound {
            let hasHeadset = AVAudioSession.sharedInstance().currentRoute.inputs.contains { $0.portType == .bluetoothHFP }
            self.secondsWithoutHeadset = hasHeadset ? 0 : self.secondsWithoutHeadset + 1
            if self.secondsWithoutHeadset >= 3 {
                CallLog.shared.write(.sound, "The glasses' or headset's sound is gone. Going back to the iPhone.", level: .warning)
                self.microphone = .phone
                self.wantsEchoRemoval = true
                self.restart("the headset is gone")
            }
        }

        // Nothing is recorded here with the glasses' video, so a quiet microphone would not show that iOS has stopped us.
        if self.microphone == .stream, !self.isInterrupted, !self.isWaitingForSound, !self.isResumePlanned, !self.engine.isRunning {
            self.restart("iOS had stopped it")
        }

        // The glasses' video brings its own sound, and GlassesCamera looks after it.
        if !self.isInterrupted, !self.isWaitingForSound, !self.isResumePlanned, self.microphone != .stream {
            if self.secondsWithoutSound >= 4 {
                // Never stop trying, only try less often.
                if self.attempts < 6 || self.secondsWithoutSound >= 30 {
                    self.attempts += 1
                    self.wantsEchoRemoval.toggle()
                    self.restart("the microphone delivers nothing")
                } else if self.status.problem == nil {
                    self.status.problem = "The microphone delivers no sound."
                    CallLog.shared.write(.sound, "The microphone delivers no sound, also after \(self.attempts) new starts.", level: .error)
                }
            } else if self.wantsEchoRemoval, !reading.hasHeardAnything, reading.pieces - self.piecesAtStart > 500 {
                self.wantsEchoRemoval = false
                self.restart("the microphone delivers only silence")
            }
        }

        self.status.pieces = reading.pieces
        self.status.level = reading.level
        self.status.gain = reading.gain
        self.status.delivery = reading.delivery
        self.checkEcho()
        self.checkBitrate()
        if !self.hasLoggedDelivery, reading.delivery > 0, reading.pieces - self.piecesAtStart > 200 {
            self.hasLoggedDelivery = true
            CallLog.shared.write(.sound, "The microphone delivers \(reading.delivery) ms at a time, at \(self.status.sampleRate) Hz.")
        }
        self.updateRoute()
        self.statusHandler?(self.status)
    }

    /// How much sound there has been up to a point in time.
    private struct SoundCount {
        var time = 0.0
        var sentBytes: Int64 = 0
        var pieces = 0
    }

    private func countSound() -> SoundCount {
        return SoundCount(time: ProcessInfo.processInfo.systemUptime, sentBytes: NTGCallEngine.sentSoundBytes, pieces: self.meter.read().pieces)
    }

    private func checkBitrate() {
        func sentBitrate(from start: SoundCount, to end: SoundCount) -> Double {
            return Double(end.sentBytes - start.sentBytes) * 8 / 1000 / max(end.time - start.time, 0.001)
        }

        let count = self.countSound()
        self.status.sentBitrate = Int(sentBitrate(from: self.lastSoundCount, to: count).rounded())
        self.status.allowedBitrate = NTGCallEngine.allowedSoundBitrate / 1000
        self.lastSoundCount = count

        let start = self.lastLoggedSoundCount
        guard count.time - start.time >= 10 else {
            return
        }
        self.lastLoggedSoundCount = count
        // Every piece is 10 ms, and every sample has 16 bits.
        let recordedSeconds = Double(count.pieces - start.pieces) / 100
        let recordedBitrate = recordedSeconds * Double(self.status.sampleRate) * 16 / 1000 / (count.time - start.time)
        let sent = self.status.allowedBitrate == 0
            ? "No sound has gone to Telegram yet."
            : String(format: "Your sound goes to Telegram at %.0f kbps (Opus, up to %d allowed).", sentBitrate(from: start, to: count), self.status.allowedBitrate)
        let recorded = String(format: "From the microphone come %.0f kbps, not compressed (%d Hz).", recordedBitrate, self.status.sampleRate)
        CallLog.shared.write(.sound, "\(sent) \(recorded)")

        let played = self.playback.takeReading()
        self.status.gaps += played.gaps
        self.status.reserve = played.reserve
        if played.hasSound {
            CallLog.shared.write(.sound, "In your ears: \(played.gaps) gaps, \(played.reserve) ms in reserve. The others' sound came at most \(played.longestWait) ms apart and is played \(played.request) ms at a time.", level: played.gaps > 2 ? .warning : .info)
        }
    }

    private func checkEcho() {
        guard let echoRemover = self.echoRemover else {
            return
        }
        self.status.echoDelay = echoRemover.delay
        self.status.echoReduction = echoRemover.reduction
        if self.status.echoDelay >= 0, abs(self.status.echoDelay - self.loggedEchoDelay) >= 100 {
            self.loggedEchoDelay = self.status.echoDelay
            CallLog.shared.write(.sound, "The others' voices come back from the glasses after about \(self.status.echoDelay) ms and are being taken out.")
        }
    }

    private func restart(_ reason: String) {
        self.stopEngine()
        self.secondsWithoutHeadset = 0
        self.secondsWithoutSound = 0
        self.status.restarts += 1
        self.meter.forgetSound()
        self.piecesAtStart = self.meter.read().pieces
        self.hasLoggedDelivery = false
        let start = ProcessInfo.processInfo.systemUptime
        do {
            try self.configureSession()
            self.raiseInputGain()
            try self.startEngine()
            self.status.problem = nil
            self.isInterrupted = false
            self.isWaitingForSound = false
            let seconds = ProcessInfo.processInfo.systemUptime - start
            CallLog.shared.write(.sound, "Sound started because \(reason): \(Self.describeRoute()), \(self.status.sampleRate) Hz, echo removal \(self.status.removesEcho ? "on" : "off"), played at \(Int(AVAudioSession.sharedInstance().sampleRate)) Hz. " + String(format: "It took %.2f seconds.", seconds))
        } catch where Self.isTaken(error) {
            // Not the fault of this microphone, so keep it.
            if !self.isWaitingForSound {
                CallLog.shared.write(.sound, "Another app has the sound, and iOS does not let us have it now (\((error as NSError).code)). Trying again every few seconds.", level: .warning)
            }
            self.isWaitingForSound = true
            self.nextAttempt = ProcessInfo.processInfo.systemUptime + 3
            self.status.problem = "Another app has the sound."
        } catch where self.microphone != .phone {
            CallLog.shared.write(.sound, "It is not possible to use \(self.microphone.name): \(error.localizedDescription) Using the iPhone.", level: .warning)
            self.microphone = .phone
            self.restart("the headset cannot be used")
            return
        } catch {
            self.status.problem = error.localizedDescription
            CallLog.shared.write(.sound, "Sound could not be started (\(reason)): \(error.localizedDescription) [\((error as NSError).domain) \((error as NSError).code)]", level: .error)
        }
        self.updateRoute()
        self.statusHandler?(self.status)
        self.microphoneHandler?(self.microphone)
    }

    private static func isTaken(_ error: any Error) -> Bool {
        switch AVAudioSession.ErrorCode(rawValue: (error as NSError).code) {
        case .cannotInterruptOthers, .cannotStartPlaying, .cannotStartRecording, .insufficientPriority, .isBusy, .siriIsRecording:
            return true
        default:
            return false
        }
    }

    private func updateRoute() {
        let route = AVAudioSession.sharedInstance().currentRoute
        self.status.input = route.inputs.map(\.portName).joined(separator: ", ")
        self.status.output = route.outputs.map(\.portName).joined(separator: ", ")
    }

    private static func describeRoute() -> String {
        let route = AVAudioSession.sharedInstance().currentRoute
        let inputs = route.inputs.map(\.portType.rawValue).joined(separator: "+")
        let outputs = route.outputs.map(\.portType.rawValue).joined(separator: "+")
        return "microphone \(inputs.isEmpty ? "none" : inputs), loudspeaker \(outputs.isEmpty ? "none" : outputs)"
    }
    // MARK: - Sound session and engine

    private func configureSession() throws {
        let session = AVAudioSession.sharedInstance()
        // Small pieces, little delay. iOS takes what the hardware can do. Over Bluetooth the delay is long anyway, and
        // larger pieces are safer.
        try? session.setPreferredIOBufferDuration(self.microphone == .stream ? 0.02 : 0.01)
        // All of them mix with other apps. Otherwise any video or song elsewhere would end the sound of the call.
        switch self.microphone {
        case .phone:
            // Not the modes videoChat or voiceChat: they let iOS pick a Bluetooth microphone. With the glasses connected
            // that is theirs, and Meta says it can fail without a word when their camera is running.
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .mixWithOthers])
            try session.setActive(true)
        case .bluetooth:
            try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP, .mixWithOthers])
            try session.setActive(true)
            // It can take a moment until iOS lists it.
            var headset: AVAudioSessionPortDescription?
            for attempt in 0 ..< 12 where headset == nil {
                if attempt > 0 {
                    Thread.sleep(forTimeInterval: 0.25)
                }
                headset = session.availableInputs?.first { $0.portType == .bluetoothHFP }
            }
            guard let headset else {
                throw AudioError(errorDescription: "No Bluetooth microphone was found.")
            }
            try session.setPreferredInput(headset)
        case .phoneWithHeadset:
            try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothA2DP, .mixWithOthers])
            try session.setActive(true)
            if let microphone = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                try session.setPreferredInput(microphone)
            }
            for _ in 0 ..< 12 where !session.currentRoute.outputs.contains(where: { $0.portType == .bluetoothA2DP }) {
                Thread.sleep(forTimeInterval: 0.25)
            }
            guard session.currentRoute.outputs.contains(where: { $0.portType == .bluetoothA2DP }) else {
                throw AudioError(errorDescription: "No Bluetooth loudspeaker was found.")
            }
        case .stream:
            // Recording through iOS would switch the glasses to the quality of a phone call.
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        }
    }

    private func raiseInputGain() {
        let session = AVAudioSession.sharedInstance()
        if session.isInputGainSettable {
            try? session.setInputGain(1)
        }
    }

    private func stopEngine() {
        // Even asking for the input node would make an engine that only plays want a microphone.
        if self.hasTap {
            self.engine.inputNode.removeTap(onBus: 0)
            self.hasTap = false
        }
        self.streamRecorder = nil
        if let echoRemover = self.echoRemover, self.status.echoDelay >= 0 {
            CallLog.shared.write(.sound, "Echo at the end: after \(self.status.echoDelay) ms, " + String(format: "%.0f dB quieter, ", self.status.echoReduction) + "lined up again \(echoRemover.jumps) times.")
        }
        self.echoRemover = nil
        self.loggedEchoDelay = -1
        self.status.echoDelay = -1
        self.status.echoReduction = 0
        self.engine.stop()
        self.engine = AVAudioEngine()
    }

    private func startEngine() throws {
        let engine = self.engine
        // Not over Bluetooth: Meta knows of no working setup with it there, and a headset has little echo.
        let removesEcho = self.wantsEchoRemoval && self.microphone == .phone
        if removesEcho {
            try engine.inputNode.setVoiceProcessingEnabled(true)
        }

        guard let playbackFormat = AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 1) else {
            throw AudioError(errorDescription: "The loudspeaker cannot be used.")
        }
        // iOS removes echo only from its own microphones.
        let echoRemover = self.microphone == .stream && self.removesStreamEcho ? EchoRemover() : nil
        self.echoRemover = echoRemover
        let playback = self.playback
        let source = AVAudioSourceNode(format: playbackFormat) { _, _, frameCount, bufferList -> OSStatus in
            for buffer in UnsafeMutableAudioBufferListPointer(bufferList) {
                if let samples = buffer.mData?.assumingMemoryBound(to: Float.self) {
                    playback.read(into: samples, count: Int(frameCount))
                    echoRemover?.notePlayed(samples, count: Int(frameCount))
                }
            }
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: playbackFormat)
        // What has piled up in the meantime would stay as a delay.
        playback.clear()

        guard self.microphone != .stream else {
            engine.prepare()
            try engine.start()
            self.inputFormat = nil
            self.status.sampleRate = 0
            self.status.removesEcho = echoRemover != nil
            return
        }

        let inputFormat = engine.inputNode.outputFormat(forBus: 0)
        guard let recorder = self.makeRecorder(inputFormat) else {
            throw AudioError(errorDescription: "The microphone cannot be used (\(inputFormat.sampleRate) Hz, \(inputFormat.channelCount) channels).")
        }
        engine.inputNode.installTap(onBus: 0, bufferSize: 960, format: inputFormat) { buffer, _ in
            recorder.take(buffer)
        }
        self.hasTap = true

        engine.prepare()
        try engine.start()
        self.inputFormat = inputFormat
        self.status.sampleRate = Int(inputFormat.sampleRate)
        self.status.removesEcho = removesEcho
    }

    private func makeRecorder(_ format: AVAudioFormat) -> Recorder? {
        let leveler = VoiceLeveler(maximumGain: self.microphone == .bluetooth ? 12 : 6)
        return Recorder(inputFormat: format, echoRemover: self.echoRemover, leveler: leveler, meter: self.meter, handler: { [weak self] piece in
            self?.captureHandler?(piece)
        })
    }

    private struct AudioError: LocalizedError {
        let errorDescription: String?
    }
}

/// Turns what one engine's microphone delivers into the pieces ntgcalls wants. Used on one audio thread only.
private final class Recorder {
    private let monoFormat: AVAudioFormat
    private let converter: AVAudioConverter
    private let meter: SoundMeter
    private let handler: (Data) -> Void
    private let echoRemover: EchoRemover?
    private var leveler: VoiceLeveler
    private var pending = Data()

    init?(inputFormat: AVAudioFormat, echoRemover: EchoRemover?, leveler: VoiceLeveler, meter: SoundMeter, handler: @escaping (Data) -> Void) {
        guard
            inputFormat.sampleRate > 0,
            inputFormat.channelCount > 0,
            let monoFormat = AVAudioFormat(standardFormatWithSampleRate: inputFormat.sampleRate, channels: 1),
            let outputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: CallAudio.sampleRate, channels: 1, interleaved: true),
            let converter = AVAudioConverter(from: monoFormat, to: outputFormat)
        else {
            return nil
        }
        self.monoFormat = monoFormat
        self.converter = converter
        self.echoRemover = echoRemover
        self.leveler = leveler
        self.meter = meter
        self.handler = handler
    }

    func take(_ buffer: AVAudioPCMBuffer) {
        // With echo removal on, the microphone can have more channels. The first one is the voice.
        guard
            buffer.frameLength > 0,
            let mono = AVAudioPCMBuffer(pcmFormat: self.monoFormat, frameCapacity: buffer.frameLength),
            let monoSamples = mono.floatChannelData
        else {
            return
        }
        mono.frameLength = buffer.frameLength
        // Interleaved channels sit next to each other, others behind each other.
        let stride = buffer.stride
        if let channels = buffer.floatChannelData {
            for index in 0 ..< Int(buffer.frameLength) {
                monoSamples[0][index] = channels[0][index * stride]
            }
        } else if let channels = buffer.int16ChannelData {
            for index in 0 ..< Int(buffer.frameLength) {
                monoSamples[0][index] = Float(channels[0][index * stride]) / 32768
            }
        } else {
            return
        }
        self.meter.note(delivery: Int(Double(buffer.frameLength) / self.monoFormat.sampleRate * 1000))

        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * CallAudio.sampleRate / self.monoFormat.sampleRate) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: self.converter.outputFormat, frameCapacity: capacity) else {
            return
        }
        var isConsumed = false
        self.converter.convert(to: output, error: nil) { _, status in
            if isConsumed {
                status.pointee = .noDataNow
                return nil
            }
            isConsumed = true
            status.pointee = .haveData
            return mono
        }
        guard output.frameLength > 0, let samples = output.int16ChannelData else {
            return
        }

        self.pending.append(UnsafeBufferPointer(start: samples[0], count: Int(output.frameLength)))
        while self.pending.count >= CallAudio.bytesPerPiece {
            var piece = Data(self.pending.prefix(CallAudio.bytesPerPiece))
            self.pending = Data(self.pending.dropFirst(CallAudio.bytesPerPiece))
            // Before the voice is made louder: the echo must still be as loud as it came.
            self.echoRemover?.process(&piece)
            self.leveler.process(&piece, othersSpeak: self.echoRemover?.othersSpeak ?? false)
            self.meter.add(piece, gain: self.leveler.gain)
            self.handler(piece)
        }
    }
}

/// Takes the others' voices out of what the microphone in the glasses' video hears. For that it needs what was played, in
/// step with what was recorded: for every piece from the microphone, one piece of what went to the loudspeaker.
private final class EchoRemover: @unchecked Sendable {
    private static let samplesPerPiece = CallAudio.bytesPerPiece / 2
    /// Bluetooth can hold back the microphone for a while and then deliver everything at once.
    private static let capacity = Int(CallAudio.sampleRate) * 3 / 2
    /// If this much is left even after such a burst, sound from the microphone was lost, and the two are out of step. What
    /// was played must never come after its echo.
    private static let mostLeft = Int(CallAudio.sampleRate) * 6 / 100
    private static let leftAfterwards = Int(CallAudio.sampleRate) * 2 / 100

    private struct Storage {
        var samples = [Int16](repeating: 0, count: EchoRemover.capacity)
        var start = 0
        var count = 0

        mutating func drop(_ number: Int) {
            self.start = (self.start + number) % self.samples.count
            self.count -= number
        }
    }

    private let remover: NTGEchoRemover
    private let storage = OSAllocatedUnfairLock(uncheckedState: Storage())

    // Used only where the microphone's sound is taken.
    private var played = [Int16](repeating: 0, count: EchoRemover.samplesPerPiece)
    private var pieces = 0
    private var leastLeft = Int.max
    private var piecesSinceOthers = Int.max
    /// How often the two were out of step.
    private(set) var jumps = 0

    init?() {
        guard let remover = NTGEchoRemover() else {
            CallLog.shared.write(.sound, "The echo canceller could not be made.", level: .warning)
            return nil
        }
        self.remover = remover
    }

    var delay: Int {
        return self.remover.delay
    }

    var reduction: Double {
        return self.remover.reduction
    }

    /// Whether the others were to be heard in the last second. Their echo comes late.
    var othersSpeak: Bool {
        return self.piecesSinceOthers < 100
    }

    /// Called on the loudspeaker's thread, also when it plays silence.
    func notePlayed(_ samples: UnsafePointer<Float>, count: Int) {
        self.storage.withLockUnchecked { storage in
            let capacity = storage.samples.count
            for index in 0 ..< count {
                storage.samples[(storage.start + storage.count) % capacity] = Int16(max(-1, min(1, samples[index])) * 32767)
                if storage.count < capacity {
                    storage.count += 1
                } else {
                    storage.start = (storage.start + 1) % capacity
                }
            }
        }
    }

    func process(_ piece: inout Data) {
        self.takePlayed()
        let energy = self.played.reduce(Float(0)) { sum, sample in
            let value = Float(sample) / 32768
            return sum + value * value
        }
        if (energy / Float(self.played.count)).squareRoot() > 0.003 {
            self.piecesSinceOthers = 0
        } else if self.piecesSinceOthers < Int.max {
            self.piecesSinceOthers += 1
        }
        piece.withUnsafeMutableBytes { bytes in
            if let recorded = bytes.bindMemory(to: Int16.self).baseAddress {
                self.remover.process(recorded: recorded, played: self.played)
            }
        }
    }

    /// Fills `played` with the next piece, or with silence when nothing is there yet.
    private func takePlayed() {
        let size = Self.samplesPerPiece
        let left = self.storage.withLockUnchecked { storage -> Int in
            let capacity = storage.samples.count
            guard storage.count >= size else {
                for index in 0 ..< size {
                    self.played[index] = 0
                }
                return storage.count
            }
            for index in 0 ..< size {
                self.played[index] = storage.samples[(storage.start + index) % capacity]
            }
            storage.drop(size)
            return storage.count
        }
        self.leastLeft = min(self.leastLeft, left)
        self.pieces += 1
        guard self.pieces >= 300 else {
            return
        }
        // The least over 3 seconds: right after a burst there should be almost nothing.
        if self.leastLeft > Self.mostLeft {
            let excess = self.leastLeft - Self.leftAfterwards
            self.storage.withLockUnchecked { $0.drop(excess) }
            self.jumps += 1
        }
        self.pieces = 0
        self.leastLeft = Int.max
    }
}

/// Brings a quiet voice up to a normal volume. The glasses' microphone is quiet, and nothing after this makes it louder.
private struct VoiceLeveler {
    /// How loud speech should be on average, with 1 as the loudest possible sound.
    private static let target: Float = 0.12
    /// Anything quieter counts as silence and does not change the volume, or the noise would swell in every pause.
    private static let silence: Float = 0.003

    let maximumGain: Float
    private(set) var gain: Float = 1
    private var speech: Float = 0

    init(maximumGain: Float) {
        self.maximumGain = maximumGain
    }

    mutating func process(_ piece: inout Data, othersSpeak: Bool) {
        let maximumGain = self.maximumGain
        var gain = self.gain
        var speech = self.speech
        piece.withUnsafeMutableBytes { bytes in
            let samples = bytes.bindMemory(to: Int16.self)
            guard !samples.isEmpty else {
                return
            }
            let energy = samples.reduce(Float(0)) { sum, sample in
                let value = Float(sample) / 32768
                return sum + value * value
            }
            let loudness = (energy / Float(samples.count)).squareRoot()
            // While the others speak, a quiet sound may be what is left of their echo. It must not turn up the volume.
            if loudness > Self.silence, !othersSpeak || (speech > 0 && loudness > speech) {
                // Much quieter than the voice so far is a pause: forget the voice only slowly then.
                let isPause = loudness < speech * 0.3
                speech += (loudness - speech) * (loudness > speech ? 0.25 : isPause ? 0.001 : 0.01)
            }
            let wanted = speech > 0 ? min(max(Self.target / speech, 1), maximumGain) : 1
            // Quickly quieter, slowly louder.
            let next = gain + (wanted - gain) * (wanted < gain ? 0.3 : 0.03)
            let step = (next - gain) / Float(samples.count)
            for index in samples.indices {
                gain += step
                samples[index] = Int16(Self.limit(Float(samples[index]) / 32768 * gain) * 32767)
            }
            gain = next
        }
        self.gain = gain
        self.speech = speech
    }

    /// Rounds off peaks instead of cutting them.
    private static func limit(_ value: Float) -> Float {
        let size = abs(value)
        guard size > 0.7 else {
            return value
        }
        return (value < 0 ? -1 : 1) * (0.7 + 0.3 * tanh((size - 0.7) / 0.3))
    }
}

/// Counts what the microphone delivers and how loud it is.
private final class SoundMeter: @unchecked Sendable {
    struct Reading {
        var pieces = 0
        var level: Float = 0
        var gain: Float = 1
        var delivery = 0
        var hasHeardAnything = false
    }

    private let reading = OSAllocatedUnfairLock(initialState: Reading())

    func add(_ piece: Data, gain: Float) {
        let loudest = piece.withUnsafeBytes { bytes in
            bytes.bindMemory(to: Int16.self).reduce(Float(0)) { max($0, abs(Float($1))) } / 32768
        }
        self.reading.withLock { reading in
            reading.pieces += 1
            reading.level = max(loudest, reading.level * 0.97)
            reading.gain = gain
            if loudest > 0 {
                reading.hasHeardAnything = true
            }
        }
    }

    func note(delivery: Int) {
        self.reading.withLock { $0.delivery = delivery }
    }

    func forgetSound() {
        self.reading.withLock { reading in
            reading.delivery = 0
            reading.level = 0
            reading.hasHeardAnything = false
        }
    }

    func read() -> Reading {
        return self.reading.withLock { $0 }
    }
}

/// Holds what has arrived until the loudspeaker asks for it. The others' sound comes unevenly, so some is kept in reserve:
/// more after every hole, and less again when all is well. The clocks of the two sides also differ a little. Before that
/// makes a hole or a delay, a moment is played twice or left out, blended so that it is hard to hear.
private final class SampleQueue: @unchecked Sendable {
    struct Reading {
        var gaps = 0
        var reserve = 0
        var longestWait = 0
        var request = 0
        var hasSound = false
    }

    // In samples of 48 kHz.
    private static let capacity = 48_000
    private static let smallestReserve = 1_200
    private static let largestReserve = 7_200
    private static let blend = 240
    /// More than this is a delay that nobody needs.
    private static let mostSamples = 14_400
    /// Quieter is silence, and a hole in it does not matter.
    private static let audible: Float = 0.003

    private struct Storage {
        var samples = [Float](repeating: 0, count: SampleQueue.capacity)
        var start = 0
        var count = 0
        /// Waits until there is enough in reserve.
        var isFilling = true
        var mustFadeIn = false
        var reserve = SampleQueue.smallestReserve
        /// The least that was left after a request in the last second.
        var leastLeft = Int.max
        var samplesSinceCheck = 0
        var calmSeconds = 0
        var lastSample: Float = 0
        var peak: Float = 0
        var lastWrite = 0.0
        var reading = Reading()

        subscript(index: Int) -> Float {
            return self.samples[(self.start + index) % self.samples.count]
        }

        mutating func drop(_ number: Int) {
            self.start = (self.start + number) % self.samples.count
            self.count -= number
        }
    }

    private let storage = OSAllocatedUnfairLock(uncheckedState: Storage())

    func write(_ data: Data) {
        let now = ProcessInfo.processInfo.systemUptime
        self.storage.withLockUnchecked { storage in
            let wait = now - storage.lastWrite
            storage.lastWrite = now
            // After a longer pause, nobody was there to be heard.
            if wait < 1 {
                storage.reading.longestWait = max(storage.reading.longestWait, Int(wait * 1000))
            }
            let capacity = storage.samples.count
            data.withUnsafeBytes { bytes in
                for sample in bytes.bindMemory(to: Int16.self) {
                    storage.samples[(storage.start + storage.count) % capacity] = Float(sample) / 32768
                    if storage.count < capacity {
                        storage.count += 1
                    } else {
                        storage.start = (storage.start + 1) % capacity
                    }
                }
            }
        }
    }

    func clear() {
        self.storage.withLockUnchecked { storage in
            storage.start = 0
            storage.count = 0
            storage.isFilling = true
            storage.leastLeft = Int.max
            storage.samplesSinceCheck = 0
            storage.lastSample = 0
        }
    }

    /// What has happened since the last time.
    func takeReading() -> Reading {
        return self.storage.withLockUnchecked { storage in
            var reading = storage.reading
            reading.reserve = storage.reserve * 1000 / Int(CallAudio.sampleRate)
            storage.reading = Reading()
            return reading
        }
    }

    func read(into output: UnsafeMutablePointer<Float>, count: Int) {
        self.storage.withLockUnchecked { storage in
            storage.reading.request = count * 1000 / Int(CallAudio.sampleRate)
            if storage.isFilling {
                guard storage.count >= count + storage.reserve + 480 else {
                    Self.fadeOut(storage.lastSample, output, from: 0, to: count)
                    storage.lastSample = 0
                    return
                }
                storage.isFilling = false
                storage.mustFadeIn = true
            }
            if storage.count >= count {
                Self.play(&storage, output, count)
            } else {
                Self.playRest(&storage, output, count)
            }
            var peak: Float = 0
            for index in 0 ..< count {
                peak = max(peak, abs(output[index]))
            }
            storage.peak = max(peak, storage.peak * 0.5)
            if peak > Self.audible {
                storage.reading.hasSound = true
            }
        }
    }

    private static func play(_ storage: inout Storage, _ output: UnsafeMutablePointer<Float>, _ count: Int) {
        var skipped = 0
        var repeated = 0
        if storage.samplesSinceCheck >= Int(CallAudio.sampleRate) {
            if storage.leastLeft > storage.reserve + 1_440 {
                skipped = storage.leastLeft - storage.reserve
            } else if storage.leastLeft < storage.reserve / 2, count >= 2 * self.blend {
                repeated = self.blend
            }
            storage.calmSeconds += 1
            if storage.calmSeconds >= 60 {
                storage.calmSeconds = 0
                storage.reserve = max(storage.reserve - self.blend, self.smallestReserve)
            }
            storage.samplesSinceCheck = 0
            storage.leastLeft = Int.max
        }
        if storage.count - count > self.mostSamples {
            skipped = storage.count - count - storage.reserve
            repeated = 0
        }
        skipped = min(skipped, storage.count - count)

        let blend = min(self.blend, count)
        for index in 0 ..< count {
            var sample: Float
            if skipped > 0 {
                let new = storage[index + skipped]
                let share = Float(index) / Float(blend)
                sample = index < blend ? storage[index] * (1 - share) + new * share : new
            } else if repeated > 0, index >= repeated {
                let old = storage[index - repeated]
                let share = Float(index - repeated) / Float(blend)
                sample = index < repeated + blend ? storage[index] * (1 - share) + old * share : old
            } else {
                sample = storage[index]
            }
            if storage.mustFadeIn, index < blend {
                sample *= Float(index) / Float(blend)
            }
            output[index] = sample
        }
        storage.mustFadeIn = false
        storage.lastSample = output[count - 1]
        storage.drop(count + skipped - repeated)
        storage.leastLeft = min(storage.leastLeft, storage.count)
        storage.samplesSinceCheck += count
    }

    /// There is not enough. Plays what is there and lets it fade away instead of breaking off.
    private static func playRest(_ storage: inout Storage, _ output: UnsafeMutablePointer<Float>, _ count: Int) {
        let available = storage.count
        for index in 0 ..< available {
            output[index] = storage[index]
        }
        self.fadeOut(available > 0 ? output[available - 1] : storage.lastSample, output, from: available, to: count)
        if storage.peak > self.audible {
            storage.reading.gaps += 1
            storage.reserve = min(storage.reserve + 960, self.largestReserve)
            storage.calmSeconds = 0
        }
        storage.drop(available)
        storage.lastSample = 0
        storage.isFilling = true
        storage.leastLeft = Int.max
        storage.samplesSinceCheck = 0
    }

    private static func fadeOut(_ sample: Float, _ output: UnsafeMutablePointer<Float>, from start: Int, to end: Int) {
        let length = min(self.blend, end - start)
        for index in start ..< end {
            let step = index - start
            output[index] = step < length ? sample * (1 - Float(step + 1) / Float(length)) : 0
        }
    }
}
