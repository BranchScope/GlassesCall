import Foundation

/// The two values that every app needs to talk to Telegram, from my.telegram.org. They belong to whoever uses the app, so
/// they are typed in once and kept on this iPhone only. Neither the source code nor a finished build has any.
struct TelegramKeys: Codable, Equatable {
    let id: Int
    let hash: String

    /// nil if these cannot be right.
    init?(id: String, hash: String) {
        let hash = hash.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard
            let id = Int32(id.trimmingCharacters(in: .whitespacesAndNewlines)), id > 0,
            hash.count == 32, hash.allSatisfy({ $0.isASCII && $0.isHexDigit })
        else {
            return nil
        }
        self.id = Int(id)
        self.hash = hash
    }

    /// Next to the login, and not in the folder that the Files app shows.
    private static func file() throws -> URL {
        return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("telegram-keys.json")
    }

    static func load() -> TelegramKeys? {
        guard let file = try? self.file(), let data = try? Data(contentsOf: file) else {
            return nil
        }
        return try? JSONDecoder().decode(TelegramKeys.self, from: data)
    }

    func save() throws {
        var file = try Self.file()
        try JSONEncoder().encode(self).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        // They must not travel to another phone in a backup.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try file.setResourceValues(values)
    }

    static func remove() {
        if let file = try? self.file() {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
