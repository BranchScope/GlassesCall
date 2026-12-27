import AVFoundation
import Foundation
import os

/// The phone's side of the sound: microphone in, the others out. Both directions are 48 kHz, one channel, 16 bit, in
/// pieces of 10 ms, as ntgcalls wants it.
///
/// Works on a queue of its own: starting the sound can take a second, and connecting the glasses makes iOS change it
/// several times. The screen must not wait for that.
final class CallAudio: @unchecked Sendable {
    enum Microphone {
        case phone
        /// The glasses or another headset. iOS then plays the call there, too.
        case bluetooth
    }

    struct Status: Equatable {
        var input = "none"
        var output = "none"
        var sampleRate = 0
        var removesEcho = false
        /// How many pieces of 10 ms the microphone has delivered.
        var pieces = 0
        /// The loudest recent sample, from 0 to 1.
        var level: Float = 0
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

    private let playback = SampleQueue(capacity: Int(CallAudio.sampleRate) / 2)
    private let meter = SoundMeter()

    // Used on the queue only.
    private var engine = AVAudioEngine()
    private var observers: [NSObjectProtocol] = []
    private var watchdog: DispatchSourceTimer?
    private var status = Status()
    private var microphone: Microphone = .phone
    private var isRunning = false
    private var isInterrupted = false
    private var isRestartPlanned = false
    private var lastStart = 0.0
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

    func use(_ microphone: Microphone) {
        Self.queue.async {
            self.microphone = microphone
            self.wantsEchoRemoval = true
            self.attempts = 0
            self.restart("another microphone was chosen")
        }
    }

    // MARK: - Keeping it going

    private func observe() {
        self.observers = [
            // Comes when the sound hardware changes. Usually the engine has stopped then, but starting it can bring this up
            // as well, so it is started again only if it really stands still.
            self.on(.AVAudioEngineConfigurationChange) { audio, notification in
                if notification.object as? AVAudioEngine === audio.engine {
                    audio.planRestart()
                }
            },
            self.on(AVAudioSession.routeChangeNotification) { _, _ in
                CallLog.shared.write(.sound, "iOS now uses \(CallAudio.describeRoute()).")
            },
            self.on(AVAudioSession.interruptionNotification) { audio, notification in
                let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                audio.isInterrupted = type == AVAudioSession.InterruptionType.began.rawValue
                if audio.isInterrupted {
                    CallLog.shared.write(.sound, "Something else took over the sound, for example a phone call.", level: .warning)
                } else {
                    audio.attempts = 0
                    audio.restart("the interruption is over")
                }
            },
            self.on(AVAudioSession.mediaServicesWereResetNotification) { audio, _ in
                audio.restart("iOS reset its sound system")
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

    /// Changes come in bursts, above all when the glasses connect. One start after the last of them is enough.
    private func planRestart() {
        guard !self.isRestartPlanned else {
            return
        }
        self.isRestartPlanned = true
        let sinceLastStart = ProcessInfo.processInfo.systemUptime - self.lastStart
        Self.queue.asyncAfter(deadline: .now() + max(0.7, 2.5 - sinceLastStart)) { [weak self] in
            guard let self else {
                return
            }
            self.isRestartPlanned = false
            if self.isRunning, !self.isInterrupted, !self.engine.isRunning {
                self.restart("the sound hardware changed")
            }
        }
    }

    /// iOS does not always say when the microphone has gone quiet, so look.
    private func check() {
        let reading = self.meter.read()
        self.secondsWithoutSound = reading.pieces == self.piecesAtLastCheck ? self.secondsWithoutSound + 1 : 0
        self.piecesAtLastCheck = reading.pieces

        if !self.isInterrupted, !self.isRestartPlanned {
            if self.secondsWithoutSound >= 4 {
                if self.attempts < 6 {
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
        self.updateRoute()
        self.statusHandler?(self.status)
    }

    private func restart(_ reason: String) {
        self.stopEngine()
        self.secondsWithoutSound = 0
        self.status.restarts += 1
        self.meter.forgetSound()
        self.piecesAtStart = self.meter.read().pieces
        let start = ProcessInfo.processInfo.systemUptime
        do {
            try self.configureSession()
            try self.startEngine()
            self.status.problem = nil
            let seconds = ProcessInfo.processInfo.systemUptime - start
            CallLog.shared.write(.sound, "Sound started because \(reason): \(Self.describeRoute()), \(self.status.sampleRate) Hz, echo removal \(self.status.removesEcho ? "on" : "off"). " + String(format: "It took %.2f seconds.", seconds))
        } catch {
            self.status.problem = error.localizedDescription
            CallLog.shared.write(.sound, "Sound could not be started (\(reason)): \(error.localizedDescription) [\((error as NSError).domain) \((error as NSError).code)]", level: .error)
        }
        self.lastStart = ProcessInfo.processInfo.systemUptime
        self.updateRoute()
        self.statusHandler?(self.status)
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
        switch self.microphone {
        case .phone:
            // Not the modes videoChat or voiceChat: they let iOS pick a Bluetooth microphone. With the glasses connected
            // that is theirs, and Meta says it can fail without a word when their camera is running.
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
        case .bluetooth:
            try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP])
            try session.setActive(true)
            guard let headset = session.availableInputs?.first(where: { $0.portType == .bluetoothHFP }) else {
                throw AudioError(errorDescription: "No Bluetooth microphone was found.")
            }
            try session.setPreferredInput(headset)
        }
    }

    private func stopEngine() {
        self.engine.inputNode.removeTap(onBus: 0)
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
        let playback = self.playback
        let source = AVAudioSourceNode(format: playbackFormat) { _, _, frameCount, bufferList -> OSStatus in
            for buffer in UnsafeMutableAudioBufferListPointer(bufferList) {
                if let samples = buffer.mData?.assumingMemoryBound(to: Float.self) {
                    playback.read(into: samples, count: Int(frameCount))
                }
            }
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: playbackFormat)

        let inputFormat = engine.inputNode.outputFormat(forBus: 0)
        guard let recorder = Recorder(inputFormat: inputFormat, meter: self.meter, handler: { [weak self] piece in
            self?.captureHandler?(piece)
        }) else {
            throw AudioError(errorDescription: "The microphone cannot be used (\(inputFormat.sampleRate) Hz, \(inputFormat.channelCount) channels).")
        }
        engine.inputNode.installTap(onBus: 0, bufferSize: 960, format: inputFormat) { buffer, _ in
            recorder.take(buffer)
        }

        engine.prepare()
        try engine.start()
        self.status.sampleRate = Int(inputFormat.sampleRate)
        self.status.removesEcho = removesEcho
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
    private var pending = Data()

    init?(inputFormat: AVAudioFormat, meter: SoundMeter, handler: @escaping (Data) -> Void) {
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
        self.meter = meter
        self.handler = handler
    }

    func take(_ buffer: AVAudioPCMBuffer) {
        // With echo removal on, the microphone can have more channels. The first one is the voice.
        guard
            buffer.frameLength > 0,
            let channels = buffer.floatChannelData,
            let mono = AVAudioPCMBuffer(pcmFormat: self.monoFormat, frameCapacity: buffer.frameLength),
            let monoSamples = mono.floatChannelData
        else {
            return
        }
        mono.frameLength = buffer.frameLength
        // Interleaved channels sit next to each other, others behind each other.
        let stride = buffer.stride
        for index in 0 ..< Int(buffer.frameLength) {
            monoSamples[0][index] = channels[0][index * stride]
        }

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
            let piece = Data(self.pending.prefix(CallAudio.bytesPerPiece))
            self.pending = Data(self.pending.dropFirst(CallAudio.bytesPerPiece))
            self.meter.add(piece)
            self.handler(piece)
        }
    }
}

/// Counts what the microphone delivers and how loud it is.
private final class SoundMeter: @unchecked Sendable {
    struct Reading {
        var pieces = 0
        var level: Float = 0
        var hasHeardAnything = false
    }

    private let reading = OSAllocatedUnfairLock(initialState: Reading())

    func add(_ piece: Data) {
        let loudest = piece.withUnsafeBytes { bytes in
            bytes.bindMemory(to: Int16.self).reduce(Float(0)) { max($0, abs(Float($1))) } / 32768
        }
        self.reading.withLock { reading in
            reading.pieces += 1
            reading.level = max(loudest, reading.level * 0.97)
            if loudest > 0 {
                reading.hasHeardAnything = true
            }
        }
    }

    func forgetSound() {
        self.reading.withLock { reading in
            reading.level = 0
            reading.hasHeardAnything = false
        }
    }

    func read() -> Reading {
        return self.reading.withLock { $0 }
    }
}
/// Holds what has arrived until the loudspeaker asks for it. Drops the oldest sound when too much piles up, so that the
/// call does not fall behind.
private final class SampleQueue: @unchecked Sendable {
    private struct Storage {
        var samples: [Float]
        var start = 0
        var count = 0
    }

    private let storage: OSAllocatedUnfairLock<Storage>

    init(capacity: Int) {
        self.storage = OSAllocatedUnfairLock(uncheckedState: Storage(samples: [Float](repeating: 0, count: capacity)))
    }

    func write(_ data: Data) {
        self.storage.withLockUnchecked { storage in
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

    func read(into output: UnsafeMutablePointer<Float>, count: Int) {
        self.storage.withLockUnchecked { storage in
            let capacity = storage.samples.count
            let available = min(count, storage.count)
            for index in 0 ..< available {
                output[index] = storage.samples[(storage.start + index) % capacity]
            }
            for index in available ..< count {
                output[index] = 0
            }
            storage.start = (storage.start + available) % capacity
            storage.count -= available
        }
    }
}
