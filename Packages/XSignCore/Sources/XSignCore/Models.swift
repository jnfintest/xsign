import Foundation

// MARK: - Sources

/// What a source points at.
public enum SourceKind: Codable, Hashable, Sendable {
    /// A GitHub repository whose releases carry an .ipa (one app per repo).
    case github(GitHubSource)
    /// A GitHub user or organization: one app for each of its repositories
    /// whose releases carry an .ipa.
    case githubOwner(GitHubOwnerSource)
    /// A JSON source over HTTP(S): AltStore/Feather format (many apps) or the
    /// XSign feed format (one app). Works for a homelab / NAS too.
    case feed(FeedSource)

    /// Human-readable address, e.g. `github.com/owner/repo` or `github.com/owner`.
    public var address: String {
        switch self {
        case .github(let s): return "github.com/\(s.owner)/\(s.repo)"
        case .githubOwner(let s): return "github.com/\(s.owner)"
        case .feed(let s):
            let text = s.url.absoluteString
            return text.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
        }
    }

    public var kindLabel: String {
        switch self {
        case .github: return "GitHub"
        case .githubOwner: return "GitHub owner"
        case .feed: return "Source"
        }
    }

    /// Where one of the source's apps comes from: its own repo for an owner
    /// source, otherwise the source's address.
    public func address(of app: CatalogApp) -> String {
        guard case .githubOwner(let s) = self else { return address }
        return "github.com/\(app.developer ?? s.owner)/\(app.name)"
    }

    /// Whether both point at the same thing. GitHub names ignore case.
    public func matches(_ other: SourceKind) -> Bool {
        switch (self, other) {
        case (.github(let a), .github(let b)): return a.appID == b.appID && a.assetPattern == b.assetPattern
        case (.githubOwner(let a), .githubOwner(let b)):
            return a.owner.lowercased() == b.owner.lowercased() && a.assetPattern == b.assetPattern
        default: return self == other
        }
    }

    /// Parses what a user pastes: a GitHub repo URL / `owner/repo`, a GitHub
    /// owner's URL / name, or any other http(s) URL as a JSON source.
    public static func parse(_ input: String) -> SourceKind? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }

        // Bare "owner/repo".
        let shorthand = text.split(separator: "/", omittingEmptySubsequences: false)
        if shorthand.count == 2, !text.contains(":"), !text.contains("."),
           !shorthand[0].isEmpty, !shorthand[1].isEmpty {
            return .github(GitHubSource(owner: String(shorthand[0]), repo: String(shorthand[1])))
        }

        // Bare "owner".
        if isGitHubName(text), text.lowercased() != "localhost" {
            return .githubOwner(GitHubOwnerSource(owner: text))
        }

        if !text.lowercased().hasPrefix("http://") && !text.lowercased().hasPrefix("https://") {
            text = "https://" + text
        }
        guard let url = URL(string: text), let host = url.host?.lowercased() else { return nil }

        if host == "github.com" || host == "www.github.com" {
            let parts = url.path.split(separator: "/").map(String.init)
            guard let first = parts.first else { return nil }
            // github.com/orgs/<name>/… is an organization's own page.
            if first == "orgs", parts.count >= 2 { return .githubOwner(GitHubOwnerSource(owner: parts[1])) }
            guard parts.count >= 2 else { return .githubOwner(GitHubOwnerSource(owner: first)) }
            var repo = parts[1]
            if repo.hasSuffix(".git") { repo = String(repo.dropLast(4)) }
            return .github(GitHubSource(owner: parts[0], repo: repo))
        }
        guard host.contains(".") || host == "localhost" || url.port != nil else { return nil }
        return .feed(FeedSource(url: url))
    }

    /// Letters, digits and hyphens (company-managed accounts also have an
    /// underscore), at most 39 characters.
    private static func isGitHubName(_ text: String) -> Bool {
        text.range(of: "^[A-Za-z0-9][A-Za-z0-9_-]{0,38}$", options: .regularExpression) != nil
    }
}

public struct GitHubSource: Codable, Hashable, Sendable {
    public var owner: String
    public var repo: String
    /// Glob matched against release asset names.
    public var assetPattern: String

    public init(owner: String, repo: String, assetPattern: String = "*.ipa") {
        self.owner = owner
        self.repo = repo
        self.assetPattern = assetPattern
    }

    /// ID of the repo's app in a catalog, the same whether the repo was added
    /// itself or comes from its owner.
    public var appID: String { "github:\(owner.lowercased())/\(repo.lowercased())" }
}

public struct GitHubOwnerSource: Codable, Hashable, Sendable {
    /// User or organization name.
    public var owner: String
    /// Glob matched against release asset names.
    public var assetPattern: String

    public init(owner: String, assetPattern: String = "*.ipa") {
        self.owner = owner
        self.assetPattern = assetPattern
    }

    /// Whether this owner's catalog already lists the app of a repo that was
    /// added on its own, which would then show up twice.
    public func covers(_ source: GitHubSource, in catalog: SourceCatalog) -> Bool {
        source.owner.lowercased() == owner.lowercased() && source.assetPattern == assetPattern
            && catalog.apps.contains { $0.id == source.appID }
    }
}

public struct FeedSource: Codable, Hashable, Sendable {
    public var url: URL
    /// Send the feed token (from the keychain) as a bearer token.
    public var useToken: Bool

    public init(url: URL, useToken: Bool = false) {
        self.url = url
        self.useToken = useToken
    }
}

/// A source the user added on the Repos tab.
public struct SourceRecord: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var kind: SourceKind
    public var name: String
    public var iconURL: URL?
    public var addedAt: Date
    public var lastRefreshed: Date?
    public var lastError: String?

    public init(id: UUID = UUID(), kind: SourceKind, name: String, iconURL: URL? = nil, addedAt: Date = Date()) {
        self.id = id
        self.kind = kind
        self.name = name
        self.iconURL = iconURL
        self.addedAt = addedAt
    }
}

/// An owner with several repos added one by one. One source for the owner
/// would list them all.
public struct CombinableOwner: Hashable, Identifiable, Sendable {
    public var owner: String
    public var repos: [String]
    public var id: String { owner.lowercased() }

    public init(owner: String, repos: [String]) {
        self.owner = owner
        self.repos = repos
    }

    /// Owners with at least two such repos and no source of their own yet.
    public static func find(in sources: [SourceRecord]) -> [CombinableOwner] {
        var found: [CombinableOwner] = []
        var alreadyAdded: Set<String> = []
        for source in sources {
            switch source.kind {
            case .github(let repo):
                if let index = found.firstIndex(where: { $0.id == repo.owner.lowercased() }) {
                    found[index].repos.append(repo.repo)
                } else {
                    found.append(CombinableOwner(owner: repo.owner, repos: [repo.repo]))
                }
            case .githubOwner(let owner): alreadyAdded.insert(owner.owner.lowercased())
            case .feed: break
            }
        }
        return found.filter { $0.repos.count > 1 && !alreadyAdded.contains($0.id) }
    }
}

// MARK: - Catalog

/// What a source currently offers.
public struct SourceCatalog: Codable, Hashable, Sendable {
    public var name: String
    public var iconURL: URL?
    public var apps: [CatalogApp]
    /// Set when only part of the source could be read.
    public var warning: String?

    public init(name: String, iconURL: URL? = nil, apps: [CatalogApp], warning: String? = nil) {
        self.name = name
        self.iconURL = iconURL
        self.apps = apps
        self.warning = warning
    }
}

/// One app offered by a source, with its versions (newest first).
public struct CatalogApp: Codable, Hashable, Identifiable, Sendable {
    /// Stable within its source: the bundle ID, or `github:owner/repo`.
    public var id: String
    public var name: String
    public var bundleIdentifier: String?
    public var developer: String?
    public var subtitle: String?
    public var summary: String?
    public var iconURL: URL?
    public var tintHex: String?
    public var versions: [ReleaseInfo]

    public init(id: String, name: String, bundleIdentifier: String? = nil, developer: String? = nil,
                subtitle: String? = nil, summary: String? = nil, iconURL: URL? = nil, tintHex: String? = nil,
                versions: [ReleaseInfo]) {
        self.id = id
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.developer = developer
        self.subtitle = subtitle
        self.summary = summary
        self.iconURL = iconURL
        self.tintHex = tintHex
        self.versions = versions
    }

    /// Newest version, skipping betas unless asked for.
    public func latest(includeBetas: Bool) -> ReleaseInfo? {
        includeBetas ? versions.first : versions.first(where: { !$0.isPrerelease })
    }
}

// MARK: - Releases

public struct ReleaseAsset: Codable, Hashable, Sendable {
    public var name: String
    public var size: Int64?
    public var downloadURL: URL
    /// The download needs the GitHub token and `Accept: application/octet-stream`.
    public var isGitHubAPIAsset: Bool
    public var sha256: String?

    public init(name: String, size: Int64?, downloadURL: URL, isGitHubAPIAsset: Bool, sha256: String? = nil) {
        self.name = name
        self.size = size
        self.downloadURL = downloadURL
        self.isGitHubAPIAsset = isGitHubAPIAsset
        self.sha256 = sha256
    }
}

public struct ReleaseInfo: Codable, Hashable, Sendable, Identifiable {
    /// Stable identity of the release (tag, or version+build for feeds).
    public var id: String
    public var version: String
    public var build: String?
    public var title: String?
    public var notes: String?
    public var publishedAt: Date?
    public var pageURL: URL?
    /// GitHub pre-releases and feed betas. Shown, but skipped by updates
    /// unless the update rules include betas.
    public var isPrerelease: Bool
    public var asset: ReleaseAsset

    public init(id: String, version: String, build: String? = nil, title: String? = nil, notes: String? = nil,
                publishedAt: Date? = nil, pageURL: URL? = nil, isPrerelease: Bool = false, asset: ReleaseAsset) {
        self.id = id
        self.version = version
        self.build = build
        self.title = title
        self.notes = notes
        self.publishedAt = publishedAt
        self.pageURL = pageURL
        self.isPrerelease = isPrerelease
        self.asset = asset
    }

    public var displayVersion: String {
        if let build, !build.isEmpty, build != version { return "\(version) (\(build))" }
        return version
    }

    /// Whether this release should replace what is installed.
    public func isUpdate(over installed: InstalledRecord?) -> Bool {
        guard let installed else { return true }
        if id == installed.releaseID { return false }

        let latest = AppVersion(version)
        let current = AppVersion(installed.releaseVersion)
        if latest.isNumeric && current.isNumeric {
            if latest != current { return latest > current }
            if let b1 = build.flatMap(Int.init), let b2 = installed.build.flatMap(Int.init) { return b1 > b2 }
            return false
        }
        if let publishedAt { return publishedAt > installed.installedAt }
        return true
    }
}

// MARK: - Installed state

/// What XSign last installed. iOS does not let one app read another app's
/// version, so XSign records this itself when an install is handed to iOS.
public struct InstalledRecord: Codable, Hashable, Sendable {
    public var releaseID: String
    /// Version from the release (tag / feed), used for update comparison.
    public var releaseVersion: String
    /// `CFBundleShortVersionString` read from the signed bundle.
    public var bundleVersion: String?
    public var build: String?
    public var installedAt: Date

    public init(releaseID: String, releaseVersion: String, bundleVersion: String? = nil, build: String? = nil,
                installedAt: Date = Date()) {
        self.releaseID = releaseID
        self.releaseVersion = releaseVersion
        self.bundleVersion = bundleVersion
        self.build = build
        self.installedAt = installedAt
    }

    public var displayVersion: String {
        let v = bundleVersion ?? releaseVersion
        if let build, !build.isEmpty, build != v { return "\(v) (\(build))" }
        return v
    }
}

// MARK: - Rate limit

/// GitHub API quota as reported in the last response's headers.
public struct RateLimit: Codable, Hashable, Sendable {
    public var limit: Int
    public var remaining: Int
    public var resetAt: Date
    public var measuredAt: Date

    public init(limit: Int, remaining: Int, resetAt: Date, measuredAt: Date = Date()) {
        self.limit = limit
        self.remaining = remaining
        self.resetAt = resetAt
        self.measuredAt = measuredAt
    }

    public init?(headers: [String: String], now: Date = Date()) {
        func value(_ name: String) -> String? {
            headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
        guard
            let limit = value("X-RateLimit-Limit").flatMap(Int.init),
            let remaining = value("X-RateLimit-Remaining").flatMap(Int.init),
            let reset = value("X-RateLimit-Reset").flatMap(TimeInterval.init)
        else { return nil }
        self.init(limit: limit, remaining: remaining, resetAt: Date(timeIntervalSince1970: reset), measuredAt: now)
    }

    /// 60/hour means no (valid) token was sent.
    public var isAnonymous: Bool { limit <= 60 }
}
