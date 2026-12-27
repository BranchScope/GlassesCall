import AVFoundation
import Foundation
import os

/// The phone's side of the sound: microphone in, the others out, with iOS removing the echo. Both directions are 48 kHz,
/// one channel, 16 bit, in pieces of 10 ms, as ntgcalls wants it.
final class CallAudio: @unchecked Sendable {
    static let sampleRate = 48_000.0
    static let bytesPerPiece = 960

    /// Called on an audio thread.
    var captureHandler: ((Data) -> Void)?

    private var engine = AVAudioEngine()
    private let playback = SampleQueue(capacity: Int(CallAudio.sampleRate) / 2)
    private var pending = Data()
    private var observers: [NSObjectProtocol] = []

    func start() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .videoChat, options: [.allowBluetoothHFP, .defaultToSpeaker])
        try session.setActive(true)
        try self.startEngine()

        // Plugging in earphones or a phone call stops the engine.
        let center = NotificationCenter.default
        self.observers = [
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] notification in
                if let self, notification.object as? AVAudioEngine === self.engine {
                    self.restart()
                }
            },
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
                let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                if type == AVAudioSession.InterruptionType.ended.rawValue {
                    self?.restart()
                }
            },
        ]
    }

    func stop() {
        self.observers.forEach(NotificationCenter.default.removeObserver)
        self.observers = []
        self.stopEngine()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func play(_ samples: Data) {
        self.playback.write(samples)
    }

    private func restart() {
        self.stopEngine()
        try? AVAudioSession.sharedInstance().setActive(true)
        try? self.startEngine()
    }

    private func stopEngine() {
        self.engine.inputNode.removeTap(onBus: 0)
        self.engine.stop()
        self.engine = AVAudioEngine()
    }

    private func startEngine() throws {
        let engine = self.engine
        try engine.inputNode.setVoiceProcessingEnabled(true)

        guard
            let playbackFormat = AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 1),
            let captureFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Self.sampleRate, channels: 1, interleaved: true)
        else {
            throw CocoaError(.featureUnsupported)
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
        guard
            inputFormat.sampleRate > 0,
            let monoFormat = AVAudioFormat(standardFormatWithSampleRate: inputFormat.sampleRate, channels: 1),
            let converter = AVAudioConverter(from: monoFormat, to: captureFormat)
        else {
            throw CocoaError(.featureUnsupported)
        }
        engine.inputNode.installTap(onBus: 0, bufferSize: 960, format: inputFormat) { [weak self] buffer, _ in
            self?.capture(buffer, monoFormat: monoFormat, converter: converter)
        }

        engine.prepare()
        try engine.start()
    }

    private func capture(_ buffer: AVAudioPCMBuffer, monoFormat: AVAudioFormat, converter: AVAudioConverter) {
        // With echo removal on, the microphone can have more channels. The first one is the voice.
        guard
            buffer.frameLength > 0,
            let channels = buffer.floatChannelData,
            let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength),
            let monoSamples = mono.floatChannelData
        else {
            return
        }
        mono.frameLength = buffer.frameLength
        monoSamples[0].update(from: channels[0], count: Int(buffer.frameLength))

        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * Self.sampleRate / monoFormat.sampleRate) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else {
            return
        }
        var isConsumed = false
        converter.convert(to: output, error: nil) { _, status in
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
        while self.pending.count >= Self.bytesPerPiece {
            self.captureHandler?(Data(self.pending.prefix(Self.bytesPerPiece)))
            self.pending = Data(self.pending.dropFirst(Self.bytesPerPiece))
        }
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
