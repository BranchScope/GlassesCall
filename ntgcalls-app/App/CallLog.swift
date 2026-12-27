import Foundation

/// What happened during the last calls, for finding out what went wrong. Stays on the phone unless it is shared by hand.
/// Contains no names, messages or keys.
final class CallLog: @unchecked Sendable {
    static let shared = CallLog()

    private static let maximumLines = 1500

    private let lock = NSLock()
    private var lines: [String] = []
    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    /// Can be called on any thread.
    func write(_ text: String) {
        // The addresses of Telegram's servers and of this phone are nobody's business.
        let text = text.replacingOccurrences(of: #"\b\d{1,3}(\.\d{1,3}){3}\b"#, with: "x.x.x.x", options: .regularExpression)
            .replacingOccurrences(of: #"\b[0-9a-fA-F]{1,4}(:[0-9a-fA-F]{0,4}){4,7}\b"#, with: "x:x", options: .regularExpression)
        self.lock.withLock {
            self.lines.append("\(self.formatter.string(from: Date())) \(text)")
            if self.lines.count > Self.maximumLines {
                self.lines.removeFirst(self.lines.count - Self.maximumLines)
            }
        }
    }

    var text: String {
        return self.lock.withLock { self.lines.joined(separator: "\n") }
    }
}