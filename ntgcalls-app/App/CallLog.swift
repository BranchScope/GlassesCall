import Foundation
import UIKit

/// What happened, for finding out what went wrong. Written to a file at once, so that it survives a crash. Stays on the
/// phone unless it is shared by hand. Contains no names, messages or keys.
final class CallLog: @unchecked Sendable {
    enum Area: String {
        case app = "App"
        case call = "Call"
        case sound = "Sound"
        case glasses = "Glasses"
        case video = "Video"
        case telegram = "Telegram"
        /// What ntgcalls and WebRTC say themselves. Not made for people.
        case technical = "ntgcalls"
    }

    enum Level: String {
        case info = " "
        case warning = "!"
        case error = "X"
    }

    struct Entry: Identifiable {
        let id: Int
        let date: Date
        let area: Area
        let level: Level
        let text: String
    }

    static let shared = CallLog()

    private static let maximumEntries = 1500
    private static let maximumFiles = 6
    private static let maximumTechnicalLinesPerSecond = 15

    let file: URL
    /// The logs of earlier starts of the app, newest first.
    let earlierFiles: [URL]

    private let queue = DispatchQueue(label: "log", qos: .utility)
    private let lock = NSLock()
    private var storedEntries: [Entry] = []

    // Used on the queue only.
    private let handle: FileHandle?
    private let timeFormatter = CallLog.formatter("HH:mm:ss.SSS")
    private let addresses = [#"\b\d{1,3}(\.\d{1,3}){3}\b"#, #"\b[0-9a-fA-F]{1,4}(:[0-9a-fA-F]{0,4}){4,7}\b"#].compactMap { try? NSRegularExpression(pattern: $0) }
    private var nextId = 0
    private var technicalSecond = 0
    private var technicalLines = 0
    private var omittedLines = 0

    private init() {
        let manager = FileManager.default
        let folder = URL.documentsDirectory.appendingPathComponent("Logs", isDirectory: true)
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = ((try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "txt" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        for file in files.dropFirst(Self.maximumFiles - 1) {
            try? manager.removeItem(at: file)
        }
        self.earlierFiles = Array(files.prefix(Self.maximumFiles - 1))

        self.file = folder.appendingPathComponent("Glasses Call \(Self.formatter("yyyy-MM-dd HH.mm.ss").string(from: Date())).txt")
        let version = ProcessInfo.processInfo.operatingSystemVersionString
        try? Data("Glasses Call, iOS \(version), \(Self.model())\n\n".utf8).write(to: self.file)
        self.handle = try? FileHandle(forWritingTo: self.file)
        _ = try? self.handle?.seekToEnd()
    }

    /// Can be called on any thread and returns at once.
    func write(_ area: Area, _ text: String, level: Level = .info) {
        let date = Date()
        self.queue.async {
            if area == .technical, !self.admitTechnicalLine(date) {
                return
            }
            self.store(date, area, text, level)
        }
    }

    /// The newest ones come first.
    func entries(includingTechnical: Bool) -> [Entry] {
        let entries = self.lock.withLock { self.storedEntries }
        return entries.reversed().filter { includingTechnical || $0.area != .technical }
    }

    /// Everything of this start of the app.
    var text: String {
        return self.queue.sync { (try? String(contentsOf: self.file, encoding: .utf8)) ?? "" }
    }

    /// A flood of these would slow down the call it is meant to explain.
    private func admitTechnicalLine(_ date: Date) -> Bool {
        let second = Int(date.timeIntervalSince1970)
        if second != self.technicalSecond {
            if self.omittedLines > 0 {
                self.store(date, .technical, "\(self.omittedLines) more lines left out", .info)
            }
            self.technicalSecond = second
            self.technicalLines = 0
            self.omittedLines = 0
        }
        self.technicalLines += 1
        if self.technicalLines > Self.maximumTechnicalLinesPerSecond {
            self.omittedLines += 1
            return false
        }
        return true
    }

    private func store(_ date: Date, _ area: Area, _ text: String, _ level: Level) {
        // The addresses of Telegram's servers and of this phone are nobody's business.
        let text = self.addresses.reduce(text) { text, expression in
            expression.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "x.x.x.x")
        }
        let entry = Entry(id: self.nextId, date: date, area: area, level: level, text: text)
        self.nextId += 1
        self.lock.withLock {
            self.storedEntries.append(entry)
            if self.storedEntries.count > Self.maximumEntries {
                self.storedEntries.removeFirst(self.storedEntries.count - Self.maximumEntries * 3 / 4)
            }
        }
        let name = area.rawValue.padding(toLength: 9, withPad: " ", startingAt: 0)
        try? self.handle?.write(contentsOf: Data("\(self.timeFormatter.string(from: date)) \(level.rawValue) \(name) \(text)\n".utf8))
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }

    private static func model() -> String {
        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        var name = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.machine", &name, &size, nil, 0)
        return String(cString: name)
    }
}
