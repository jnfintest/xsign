import Foundation

/// Small secret values (tokens, .p12 passwords) kept in one JSON file inside
/// the app's own sandbox.
///
/// Not the keychain on purpose: every app XSign signs gets the profile's
/// `keychain-access-groups`, usually the wildcard `TEAMID.*`, and with it can
/// read any keychain item of that team, XSign's included. A file in XSign's
/// container is readable by XSign alone, whatever the entitlements say.
public final class SecretStore: @unchecked Sendable {
    public let fileURL: URL
    private let lock = NSLock()
    private var cache: [String: String]?

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func get(_ key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return loadLocked()?[key]
    }

    /// Stores `value` under `key`; nil or an empty string removes it.
    /// Returns false if the file could not be read or written.
    @discardableResult
    public func set(_ value: String?, for key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        // Unreadable (e.g. before the first unlock after a restart): writing
        // now would replace the other secrets with just this one.
        guard let current = loadLocked() else { return false }
        var values = current
        if let value, !value.isEmpty {
            values[key] = value
        } else {
            values.removeValue(forKey: key)
        }
        guard values != current else { return true }
        return saveLocked(values)
    }

    /// The stored values, or nil if the file exists but can't be read yet.
    /// Only a successful read (or no file at all) is cached.
    private func loadLocked() -> [String: String]? {
        if let cache { return cache }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            cache = [:]
            return [:]
        }
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        // A damaged file holds nothing usable; let the next write replace it.
        let values = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
        cache = values
        return values
    }

    private func saveLocked(_ values: [String: String]) -> Bool {
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if values.isEmpty {
                if fm.fileExists(atPath: fileURL.path) { try fm.removeItem(at: fileURL) }
            } else {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                try encoder.encode(values).write(to: fileURL, options: Self.writeOptions)
                Self.excludeFromBackup(fileURL)
            }
            cache = values
            return true
        } catch {
            return false
        }
    }

    // Readable after the first unlock, so background refresh can use the
    // tokens (the same rule the keychain items had).
    #if os(iOS)
    private static let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
    #else
    private static let writeOptions: Data.WritingOptions = [.atomic]
    #endif

    /// Keeps the file out of iCloud and computer backups, like the
    /// `ThisDeviceOnly` keychain items it replaces. Set after every write:
    /// an atomic write replaces the file and drops the flag.
    private static func excludeFromBackup(_ url: URL) {
        #if canImport(Darwin)
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        #endif
    }
}
