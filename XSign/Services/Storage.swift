import Foundation
import Security
import XSignCore

/// On-disk layout inside Application Support/XSign.
enum AppPaths {
    static let root: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("XSign", isDirectory: true)
    }()

    static var stateFile: URL { root.appendingPathComponent("state.json") }
    /// Pre-0.3 cache holding every source's catalog in one file.
    static var legacyCatalogFile: URL { root.appendingPathComponent("catalogs.json") }
    static var catalogs: URL { directory("Catalogs") }
    static func catalogFile(for sourceID: UUID) -> URL {
        catalogs.appendingPathComponent("\(sourceID.uuidString).json")
    }
    static var certificates: URL { directory("Certificates") }
    static var library: URL { directory("Library") }
    static var icons: URL { directory("Icons") }
    static var ssl: URL { directory("SSL") }
    static var secretsFile: URL { directory("Secrets").appendingPathComponent("secrets.json") }
    static var work: URL { directory("Work") }

    static func directory(_ name: String) -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Fresh scratch directory for one signing job.
    static func newWorkDirectory() -> URL {
        let url = work.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func clearWork() {
        try? FileManager.default.removeItem(at: work)
    }
}

// MARK: - Persisted records

struct CertificateRecord: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var teamName: String?
    var teamIdentifier: String?
    var applicationIdentifier: String?
    var expirationDate: Date?
    var deviceCount: Int
    var importedAt: Date

    var directory: URL { AppPaths.certificates.appendingPathComponent(id.uuidString, isDirectory: true) }
    var p12URL: URL { directory.appendingPathComponent("certificate.p12") }
    var profileURL: URL { directory.appendingPathComponent("profile.mobileprovision") }
    var passwordKey: String { "certificate.\(id.uuidString)" }

    var isExpired: Bool { expirationDate.map { $0 <= Date() } ?? false }

    var profile: ProvisioningProfile? {
        (try? Data(contentsOf: profileURL)).flatMap { try? ProvisioningProfile.parse($0) }
    }
}

/// An app XSign holds: the original (unsigned) IPA, plus the last signed copy.
/// Apps got from a source carry `catalogKey`, which links them to updates.
struct LibraryItem: Codable, Identifiable, Hashable {
    var id: UUID
    /// "<source id>|<catalog app id>" for apps from a source; nil for imports.
    var catalogKey: String?
    var sourceName: String?
    var name: String
    var bundleIdentifier: String
    var version: String
    var build: String?
    var fileSize: Int64?
    var iconFileName: String?
    var addedAt: Date
    /// Release the stored original came from (source apps only).
    var originalRelease: ReleaseInfo?
    /// Last release installed through XSign; drives update detection.
    var installed: InstalledRecord?
    var signedBundleIdentifier: String?
    var signedCertificateID: UUID?
    var signedCertificateName: String?
    var signedAt: Date?

    var directory: URL { AppPaths.library.appendingPathComponent(id.uuidString, isDirectory: true) }
    var originalURL: URL { directory.appendingPathComponent("original.ipa") }
    var signedURL: URL { directory.appendingPathComponent("\(fileStem)-signed.ipa") }
    var hasSignedCopy: Bool { signedAt != nil && FileManager.default.fileExists(atPath: signedURL.path) }

    /// Phases are tracked per catalog app when there is one, so the Apps tab and
    /// the Library show the same progress.
    var jobKey: String { catalogKey ?? id.uuidString }

    var displayVersion: String {
        if let build, !build.isEmpty, build != version { return "\(version) (\(build))" }
        return version
    }

    private var fileStem: String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let cleaned = name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        return "\(String(cleaned))-\(version)"
    }
}

enum Appearance: String, Codable, CaseIterable, Identifiable {
    case dark, light, system
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

struct AppSettings: Codable, Hashable {
    /// Whether betas (GitHub pre-releases, beta feed apps) count as updates.
    var includeBetaUpdates = false
    var appearance: Appearance = .dark
    /// Owners (lowercase) whose repos the user chose to keep as separate sources.
    var separateOwners: Set<String> = []

    init() {}

    // Missing keys fall back to defaults, so adding settings never wipes state.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        includeBetaUpdates = try c.decodeIfPresent(Bool.self, forKey: .includeBetaUpdates) ?? false
        appearance = try c.decodeIfPresent(Appearance.self, forKey: .appearance) ?? .dark
        separateOwners = try c.decodeIfPresent(Set<String>.self, forKey: .separateOwners) ?? []
    }
}

struct PersistedState: Codable {
    var sources: [SourceRecord] = []
    var library: [LibraryItem] = []
    var certificates: [CertificateRecord] = []
    var activeCertificateID: UUID?
    var settings = AppSettings()
    var rateLimit: RateLimit?

    init() {}

    init(sources: [SourceRecord], library: [LibraryItem], certificates: [CertificateRecord],
         activeCertificateID: UUID?, settings: AppSettings, rateLimit: RateLimit?) {
        self.sources = sources
        self.library = library
        self.certificates = certificates
        self.activeCertificateID = activeCertificateID
        self.settings = settings
        self.rateLimit = rateLimit
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sources = try c.decodeIfPresent([SourceRecord].self, forKey: .sources) ?? []
        library = try c.decodeIfPresent([LibraryItem].self, forKey: .library) ?? []
        certificates = try c.decodeIfPresent([CertificateRecord].self, forKey: .certificates) ?? []
        activeCertificateID = try c.decodeIfPresent(UUID.self, forKey: .activeCertificateID)
        settings = try c.decodeIfPresent(AppSettings.self, forKey: .settings) ?? AppSettings()
        rateLimit = try c.decodeIfPresent(RateLimit.self, forKey: .rateLimit)
    }
}

enum StateStore {
    static func load() -> PersistedState {
        guard let data = try? Data(contentsOf: AppPaths.stateFile) else { return PersistedState() }
        return (try? decoder.decode(PersistedState.self, from: data)) ?? PersistedState()
    }

    static func save(_ state: PersistedState) {
        write(state, to: AppPaths.stateFile)
    }

    /// Catalogs are a cache, rebuilt from the sources on every refresh. Each
    /// source has its own file, so refreshing one big source doesn't rewrite
    /// the others. All catalog file access goes through this queue.
    private static let catalogQueue = DispatchQueue(label: "com.jnfintest.xsign.catalogs", qos: .utility)

    /// Reads the cached catalogs of these sources. Slow for big sources: call
    /// it off the main thread.
    static func loadCatalogs(for sourceIDs: [UUID]) -> [UUID: SourceCatalog] {
        catalogQueue.sync {
            Self.migrateLegacyCatalogs()
            var result: [UUID: SourceCatalog] = [:]
            for id in sourceIDs {
                guard let data = try? Data(contentsOf: AppPaths.catalogFile(for: id)),
                      let catalog = try? Self.decoder.decode(SourceCatalog.self, from: data) else { continue }
                result[id] = catalog
            }
            return result
        }
    }

    /// Writes (or, for nil, deletes) one source's catalog in the background.
    static func saveCatalog(_ catalog: SourceCatalog?, for sourceID: UUID) {
        let url = AppPaths.catalogFile(for: sourceID)
        catalogQueue.async {
            if let catalog {
                Self.write(catalog, to: url, sortedKeys: false)
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private static func migrateLegacyCatalogs() {
        let legacy = AppPaths.legacyCatalogFile
        guard FileManager.default.fileExists(atPath: legacy.path) else { return }
        if let data = try? Data(contentsOf: legacy),
           let list = try? decoder.decode([String: SourceCatalog].self, from: data) {
            for (key, catalog) in list {
                guard let id = UUID(uuidString: key) else { continue }
                write(catalog, to: AppPaths.catalogFile(for: id), sortedKeys: false)
            }
        }
        try? FileManager.default.removeItem(at: legacy)
    }

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private static func write<T: Encodable>(_ value: T, to url: URL, sortedKeys: Bool = true) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = sortedKeys ? [.sortedKeys] : []
        guard let data = try? encoder.encode(value) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

// MARK: - Secrets

/// Secrets (GitHub token, feed token, .p12 passwords) live in a file inside
/// XSign's own sandbox, never in state.json and no longer in the keychain.
///
/// Apps that XSign signs get the profile's keychain groups, usually the
/// wildcard `TEAMID.*`, which lets them read every keychain item of the team,
/// XSign's included. Application Support is readable by XSign alone.
enum Secrets {
    static let githubTokenKey = "github.token"
    static let feedTokenKey = "feed.token"

    private static let store = SecretStore(fileURL: AppPaths.secretsFile)

    static func get(_ key: String) -> String? {
        _ = migrated
        return store.get(key)
    }

    static func set(_ value: String?, for key: String) {
        _ = migrated
        store.set(value, for: key)
    }

    /// Runs once per launch: moves anything still in the keychain (0.4.0 and
    /// earlier) into the store, then deletes it from the keychain so other
    /// apps on the same team can't read it any more.
    private static let migrated: Void = {
        for account in LegacyKeychain.accounts() {
            guard let value = LegacyKeychain.get(account) else { continue }
            if store.get(account) == nil, !store.set(value, for: account) { continue }
            if store.get(account) != nil { LegacyKeychain.delete(account) }
        }
    }()
}

/// Where XSign 0.4.0 and earlier kept secrets. Read only to migrate them.
private enum LegacyKeychain {
    static let service = "com.jnfintest.xsign"

    /// Accounts XSign stored under its service, e.g. "github.token".
    static func accounts() -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else { return [] }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }
    }

    static func get(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
