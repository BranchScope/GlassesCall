import CoreVideo
import Foundation

/// How smoothly the video from the glasses runs, and where pictures get lost.
final class VideoStatistics: @unchecked Sendable {
    struct Reading {
        var size = "none"
        /// All per second.
        var arrived = 0.0
        var shown = 0.0
        var sent = 0.0
        var skipped = 0.0
        /// The longest time without a new picture, in milliseconds.
        var longestGap = 0
        /// How far the video has fallen behind since it started, in milliseconds.
        var delay = 0
        /// What ntgcalls says about its video encoder.
        var encoder = "none"
        /// What handing one picture to ntgcalls takes on average, in milliseconds.
        var sendingTime = 0.0
        /// 100 % is one processor core.
        var processor = 0
    }

    private struct Counters {
        var arrived = 0
        var shown = 0
        var sent = 0
        var skipped = 0
        var longestGap = 0.0
        var sendingTime = 0.0
    }

    private static let interval = 2.0

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "video-statistics", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var counters = Counters()
    private var reading = Reading()
    private var lastArrival = 0.0
    private var lastPictureTime = 0.0
    /// The clock of the glasses and the phone's differ by this much when a picture arrives without delay.
    private var smallestOffset: Double?
    private var lastTick = 0.0
    private var lastProcessorTime = 0.0
    private var ticks = 0

    func start() {
        self.queue.async {
            self.timer?.cancel()
            self.lock.withLock {
                self.counters = Counters()
                self.reading = Reading()
                self.lastArrival = 0
                self.smallestOffset = nil
            }
            self.ticks = 0
            self.lastTick = ProcessInfo.processInfo.systemUptime
            self.lastProcessorTime = Self.processorTime()
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + Self.interval, repeating: Self.interval)
            timer.setEventHandler { [weak self] in
                self?.tick()
            }
            timer.resume()
            self.timer = timer
        }
    }

    func stop() {
        self.queue.async {
            self.timer?.cancel()
            self.timer = nil
        }
    }

    func note(encoder: String) {
        self.lock.withLock { self.reading.encoder = encoder }
    }

    func countArrival(_ pixelBuffer: CVPixelBuffer, takenAt pictureTime: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        self.lock.withLock {
            self.counters.arrived += 1
            if self.lastArrival > 0 {
                self.counters.longestGap = max(self.counters.longestGap, now - self.lastArrival)
            }
            self.lastArrival = now
            if pictureTime.isFinite {
                let offset = now - pictureTime
                // A clock that jumps belongs to a new stream.
                let isNewStream = pictureTime < self.lastPictureTime || pictureTime - self.lastPictureTime > 10
                self.lastPictureTime = pictureTime
                let smallest = isNewStream ? offset : min(self.smallestOffset ?? offset, offset)
                self.smallestOffset = smallest
                self.reading.delay = Int((offset - smallest) * 1000)
            }
            self.reading.size = "\(CVPixelBufferGetWidth(pixelBuffer)) x \(CVPixelBufferGetHeight(pixelBuffer))"
        }
    }

    func countShown() {
        self.lock.withLock { self.counters.shown += 1 }
    }

    func countSent(seconds: Double) {
        self.lock.withLock {
            self.counters.sent += 1
            self.counters.sendingTime += seconds
        }
    }

    func countSkipped() {
        self.lock.withLock { self.counters.skipped += 1 }
    }

    func read() -> Reading {
        return self.lock.withLock { self.reading }
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let processorTime = Self.processorTime()
        let elapsed = max(now - self.lastTick, 0.001)
        let processor = Int((processorTime - self.lastProcessorTime) / elapsed * 100)
        self.lastTick = now
        self.lastProcessorTime = processorTime

        let reading = self.lock.withLock {
            let counters = self.counters
            self.counters = Counters()
            self.reading.arrived = Double(counters.arrived) / elapsed
            self.reading.shown = Double(counters.shown) / elapsed
            self.reading.sent = Double(counters.sent) / elapsed
            self.reading.skipped = Double(counters.skipped) / elapsed
            self.reading.longestGap = Int(max(counters.longestGap, self.lastArrival > 0 ? now - self.lastArrival : 0) * 1000)
            self.reading.sendingTime = counters.sent > 0 ? counters.sendingTime / Double(counters.sent) * 1000 : 0
            self.reading.processor = processor
            return self.reading
        }

        self.ticks += 1
        guard self.lock.withLock({ self.lastArrival }) > 0 else {
            // Still connecting.
            return
        }
        if self.ticks % 5 == 0 || self.ticks == 2 {
            let numbers = String(
                format: "The glasses deliver %.1f pictures a second (%@, longest pause %d ms, %d ms behind). %.1f shown, %.1f sent, %.1f skipped. Sending one takes %.1f ms. Processor %d %%, temperature %@. %@",
                reading.arrived, reading.size, reading.longestGap, reading.delay, reading.shown, reading.sent, reading.skipped, reading.sendingTime, reading.processor, Self.temperature(), reading.encoder
            )
            CallLog.shared.write(.video, numbers, level: reading.arrived < 8 || reading.delay > 1000 ? .warning : .info)
        }
    }

    private static func processorTime() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double {
            return Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000
        }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    private static func temperature() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal:
            return "normal"
        case .fair:
            return "warm"
        case .serious:
            return "hot"
        case .critical:
            return "too hot"
        @unknown default:
            return "unknown"
        }
    }
}

/// Notices when the app stops reacting to touches and writes it to the log.
final class ScreenWatch: @unchecked Sendable {
    static let shared = ScreenWatch()

    private let queue = DispatchQueue(label: "screen-watch", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var askedAt: Double?
    private var hasReported = false
    private var lastTick = 0.0

    func start() {
        self.queue.async {
            guard self.timer == nil else {
                return
            }
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + 1, repeating: 0.25)
            timer.setEventHandler { [weak self] in
                self?.tick()
            }
            timer.resume()
            self.timer = timer
        }
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        // iOS stops the whole app in the background now and then. That is not a stuck screen.
        let wasAsleep = now - self.lastTick > 1
        self.lastTick = now
        if wasAsleep, self.askedAt != nil {
            self.askedAt = now
        }

        if let askedAt = self.askedAt {
            if now - askedAt > 2, !self.hasReported {
                self.hasReported = true
                CallLog.shared.write(.app, "The screen does not react any more. Last step: \(SlowSteps.shared.current).", level: .error)
            }
            return
        }
        self.askedAt = now
        DispatchQueue.main.async {
            self.queue.async {
                if let askedAt = self.askedAt {
                    let delay = ProcessInfo.processInfo.systemUptime - askedAt
                    if delay > 0.4 {
                        CallLog.shared.write(.app, String(format: "The screen was stuck for %.1f seconds.", delay), level: .warning)
                    }
                }
                self.askedAt = nil
                self.hasReported = false
            }
        }
    }
}

/// Remembers what the main thread is doing, and logs what takes long.
final class SlowSteps: @unchecked Sendable {
    static let shared = SlowSteps()

    private let lock = NSLock()
    private var name = "none"

    var current: String {
        return self.lock.withLock { self.name }
    }

    func run<Result>(_ name: String, _ body: () throws -> Result) rethrows -> Result {
        self.lock.withLock { self.name = name }
        let start = ProcessInfo.processInfo.systemUptime
        defer {
            let seconds = ProcessInfo.processInfo.systemUptime - start
            if seconds > 0.1 {
                CallLog.shared.write(.app, String(format: "Slow step: %@ took %.2f seconds.", name, seconds), level: .warning)
            }
            self.lock.withLock { self.name = "none (after: \(name))" }
        }
        return try body()
    }
}
