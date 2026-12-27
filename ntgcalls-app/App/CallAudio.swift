import AVFoundation
import Foundation
import os

/// The phone's side of the sound: microphone in, the others out. Both directions are 48 kHz, one channel, 16 bit, in
/// pieces of 10 ms, as ntgcalls wants it. Use it from the main thread.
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

    /// Called on an audio thread.
    var captureHandler: ((Data) -> Void)?
    /// Called on the main thread every second.
    var statusHandler: ((Status) -> Void)?

    private(set) var microphone: Microphone = .phone

    private let playback = SampleQueue(capacity: Int(CallAudio.sampleRate) / 2)
    private let meter = SoundMeter()
    private var engine = AVAudioEngine()
    private var observers: [NSObjectProtocol] = []
    private var watchdog: Timer?
    private var status = Status()

    private var isRunning = false
    private var isInterrupted = false
    private var wantsEchoRemoval = true
    private var piecesAtLastCheck = 0
    private var piecesAtStart = 0
    private var secondsWithoutSound = 0
    private var attempts = 0

    // MARK: - Start and stop

    func start() {
        self.isRunning = true
        self.observe()
        self.restart("start")
        let watchdog = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.check()
        }
        RunLoop.main.add(watchdog, forMode: .common)
        self.watchdog = watchdog
    }

    func stop() {
        self.isRunning = false
        self.watchdog?.invalidate()
        self.watchdog = nil
        self.observers.forEach(NotificationCenter.default.removeObserver)
        self.observers = []
        self.stopEngine()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func play(_ samples: Data) {
        self.playback.write(samples)
    }

    func use(_ microphone: Microphone) {
        self.microphone = microphone
        self.wantsEchoRemoval = true
        self.attempts = 0
        self.restart("the microphone was changed")
    }

    // MARK: - Keeping it going

    private func observe() {
        let center = NotificationCenter.default
        self.observers = [
            // Comes when the sound hardware changes. Usually the engine has stopped then, but starting it can bring this up
            // as well, so it is started again only if it really stands still.
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] notification in
                guard let self, notification.object as? AVAudioEngine === self.engine else {
                    return
                }
                CallLog.shared.write("audio: configuration changed, engine running: \(self.engine.isRunning)")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    if let self, self.isRunning, !self.isInterrupted, !self.engine.isRunning {
                        self.restart("the sound hardware changed")
                    }
                }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { notification in
                let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
                CallLog.shared.write("audio: route changed (reason \(reason)) to \(CallAudio.describeRoute())")
            },
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
                guard let self else {
                    return
                }
                let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                self.isInterrupted = type == AVAudioSession.InterruptionType.began.rawValue
                CallLog.shared.write("audio: interruption \(self.isInterrupted ? "began" : "ended")")
                if !self.isInterrupted, self.isRunning {
                    self.attempts = 0
                    self.restart("the interruption is over")
                }
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
                if let self, self.isRunning {
                    self.restart("iOS reset its sound system")
                }
            },
        ]
    }

    /// iOS does not always say when the microphone has gone quiet, so look.
    private func check() {
        let reading = self.meter.read()
        self.secondsWithoutSound = reading.pieces == self.piecesAtLastCheck ? self.secondsWithoutSound + 1 : 0
        self.piecesAtLastCheck = reading.pieces

        if !self.isInterrupted {
            if self.secondsWithoutSound >= 3 {
                if self.attempts < 6 {
                    self.attempts += 1
                    self.wantsEchoRemoval.toggle()
                    self.restart("the microphone delivers nothing")
                } else {
                    self.status.problem = "The microphone delivers no sound."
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
        CallLog.shared.write("audio: starting because: \(reason); microphone \(self.microphone), echo removal wanted \(self.wantsEchoRemoval)")
        self.stopEngine()
        self.secondsWithoutSound = 0
        self.status.restarts += 1
        self.meter.forgetSound()
        self.piecesAtStart = self.meter.read().pieces
        do {
            try self.configureSession()
            try self.startEngine()
            self.status.problem = nil
            CallLog.shared.write("audio: running, \(self.status.sampleRate) Hz, echo removal \(self.status.removesEcho), \(Self.describeRoute())")
        } catch {
            self.status.problem = error.localizedDescription
            CallLog.shared.write("audio: could not start: \(error)")
        }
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
        return "in \(inputs.isEmpty ? "none" : inputs), out \(outputs.isEmpty ? "none" : outputs)"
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
