import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Turns a GitHub repository into a one-app catalog from its releases, or a
/// GitHub owner into a catalog with an app for each repository that has one.
/// Private repositories need a token (fine-grained, Contents: Read-only).
public struct GitHubReleaseClient: Sendable {
    public var token: String?
    public var http: HTTPClient
    public var apiBase: URL

    public init(token: String?, http: HTTPClient = URLSessionHTTPClient(),
                apiBase: URL = URL(string: "https://api.github.com")!) {
        self.token = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.http = http
        self.apiBase = apiBase
    }

    struct Repository: Decodable {
        struct Owner: Decodable {
            let login: String
            let avatarUrl: URL?
        }
        let name: String
        let description: String?
        let owner: Owner
        /// Only read from repository lists.
        let pushedAt: Date?
        /// Blocked by GitHub, so its releases can't be read.
        let disabled: Bool?
    }

    struct Release: Decodable {
        let tagName: String
        let name: String?
        let body: String?
        let draft: Bool
        let prerelease: Bool
        let publishedAt: Date?
        let htmlUrl: URL?
        let assets: [Asset]
    }

    struct Asset: Decodable {
        let id: Int
        let name: String
        let size: Int64?
        let url: URL
        let browserDownloadUrl: URL?
        /// e.g. "sha256:9f2c…" (GitHub fills this in for newer uploads).
        let digest: String?

        var sha256: String? {
            guard let digest, digest.lowercased().hasPrefix("sha256:") else { return nil }
            return String(digest.dropFirst("sha256:".count))
        }
    }

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    func authorized(_ url: URL, accept: String = "application/vnd.github+json") -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("XSign", forHTTPHeaderField: "User-Agent")
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return request
    }

    private func repoURL(_ source: GitHubSource) -> URL {
        apiBase.appendingPathComponent("repos").appendingPathComponent(source.owner).appendingPathComponent(source.repo)
    }

    /// The repo's published releases with a matching asset, newest first.
    private func versions(for source: GitHubSource, limit: Int) async throws -> ([ReleaseInfo], RateLimit?) {
        var components = URLComponents(url: repoURL(source).appendingPathComponent("releases"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "per_page", value: String(limit))]
        let (data, response) = try await http.send(authorized(components.url!))
        try response.ensureSuccess(data: data, resource: "Repository \(source.owner)/\(source.repo)")
        let versions = try Self.decoder.decode([Release].self, from: data)
            .filter { !$0.draft }
            .compactMap { Self.makeInfo($0, pattern: source.assetPattern) }
        return (versions, RateLimit(headers: response.headerStrings))
    }

    /// Repository metadata + releases as a catalog, and the API quota left.
    public func catalog(for source: GitHubSource, limit: Int = 30) async throws -> (SourceCatalog, RateLimit?) {
        let resource = "Repository \(source.owner)/\(source.repo)"
        let (repoData, repoResponse) = try await http.send(authorized(repoURL(source)))
        try repoResponse.ensureSuccess(data: repoData, resource: resource)
        let repository = try Self.decoder.decode(Repository.self, from: repoData)
        let (versions, rate) = try await versions(for: source, limit: limit)

        let app = CatalogApp(
            id: source.appID,
            name: repository.name,
            developer: repository.owner.login,
            summary: repository.description,
            iconURL: repository.owner.avatarUrl,
            versions: versions
        )
        let catalog = SourceCatalog(name: repository.name, iconURL: repository.owner.avatarUrl, apps: [app])
        return (catalog, rate)
    }

    // MARK: Owners

    /// How many of an owner's repositories have their releases read, most
    /// recently updated first. Each one costs a request, and without a token
    /// GitHub allows only 60 an hour.
    public static let ownerRepoLimit = 100
    public static let ownerRepoLimitWithoutToken = 30
    private static let pageSize = 100
    /// A token can see repos of many owners; stop looking after this many pages.
    private static let maxTokenPages = 5
    private static let parallelRequests = 8

    private var hasToken: Bool { !(token ?? "").isEmpty }

    /// Every app an owner publishes: one for each repository with an .ipa in
    /// its releases. A repo that can't be read keeps its app from `previous`
    /// and is mentioned in the catalog's warning.
    public func catalog(for source: GitHubOwnerSource,
                        previous: SourceCatalog? = nil) async throws -> (SourceCatalog, RateLimit?) {
        let repositories = try await repositories(of: source.owner)
        let known = Dictionary((previous?.apps ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let checked = repositories.prefix(hasToken ? Self.ownerRepoLimit : Self.ownerRepoLimitWithoutToken)

        var results: [Int: Result<([ReleaseInfo], RateLimit?), Error>] = [:]
        await withTaskGroup(of: (Int, Result<([ReleaseInfo], RateLimit?), Error>).self) { group in
            var waiting = Array(checked.enumerated())[...]
            func startNext() {
                guard let (index, repository) = waiting.popFirst() else { return }
                let repo = GitHubSource(owner: repository.owner.login, repo: repository.name, assetPattern: source.assetPattern)
                group.addTask {
                    do { return (index, .success(try await versions(for: repo, limit: 30))) } catch { return (index, .failure(error)) }
                }
            }
            for _ in 0..<Self.parallelRequests { startNext() }
            for await (index, result) in group {
                results[index] = result
                // Once the quota is used up, asking again only fails too.
                if case .failure(SourceError.rateLimited) = result { waiting = [] }
                startNext()
            }
        }
        // Stopped halfway (left the screen, background time ran out): that says
        // nothing about the repos, so don't report them as failing.
        try Task.checkCancellation()

        var apps: [CatalogApp] = []
        var failures = 0
        var firstError: Error?
        var rates: [RateLimit] = []
        for (index, repository) in repositories.enumerated() {
            let id = GitHubSource(owner: repository.owner.login, repo: repository.name).appID
            switch results[index] {
            case .success(let (versions, rate)):
                if let rate { rates.append(rate) }
                guard !versions.isEmpty else { continue }
                // No icon: the owner's picture would make every app look the same.
                apps.append(CatalogApp(id: id, name: repository.name, developer: repository.owner.login,
                                       summary: repository.description, versions: versions))
            case .failure(let error):
                failures += 1
                if firstError == nil { firstError = error }
                if let app = known[id] { apps.append(app) }
            case nil:
                // Past the limit, or not reached before the quota ran out.
                if index < checked.count { failures += 1 }
                if let app = known[id] { apps.append(app) }
            }
        }
        if let firstError, failures == checked.count { throw firstError }

        let warning = firstError.map {
            "\(failures) of \(checked.count) repositories couldn't be read: \($0.localizedDescription)"
        }
        let owner = repositories.first?.owner
        let catalog = SourceCatalog(name: owner?.login ?? source.owner, iconURL: owner?.avatarUrl, apps: apps, warning: warning)
        // Replies arrive in any order; the lowest count of the latest hour is the newest.
        let rate = rates.max { ($0.resetAt, -$0.remaining) < ($1.resetAt, -$1.remaining) }
        return (catalog, rate)
    }

    /// The owner's repositories, most recently updated first. Private ones are
    /// only in the token's own list, never in the owner's public one.
    private func repositories(of owner: String) async throws -> [Repository] {
        var found: [Repository] = []
        if hasToken {
            do {
                for page in 1...Self.maxTokenPages {
                    let repos = try await repositoryPage(apiBase.appendingPathComponent("user/repos"), page: page,
                                                         resource: "GitHub account")
                    found += repos.filter { $0.owner.login.lowercased() == owner.lowercased() }
                    if repos.count < Self.pageSize { break }
                }
            } catch SourceError.unauthorized {
                // Some tokens can't list repos. The public list below still
                // works then, and fails too if the token itself is bad.
            }
        }
        found += try await repositoryPage(
            apiBase.appendingPathComponent("users").appendingPathComponent(owner).appendingPathComponent("repos"),
            page: 1, resource: "GitHub owner \(owner)")

        var seen = Set<String>()
        return found
            .filter { $0.disabled != true && seen.insert($0.name.lowercased()).inserted }
            .sorted { ($0.pushedAt ?? .distantPast) > ($1.pushedAt ?? .distantPast) }
    }

    private func repositoryPage(_ url: URL, page: Int, resource: String) async throws -> [Repository] {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "sort", value: "pushed"),
            URLQueryItem(name: "per_page", value: String(Self.pageSize)),
            URLQueryItem(name: "page", value: String(page)),
        ]
        let (data, response) = try await http.send(authorized(components.url!))
        try response.ensureSuccess(data: data, resource: resource)
        return try Self.decoder.decode([Repository].self, from: data)
    }

    /// Current quota without spending any (the rate-limit endpoint is free).
    public func rateLimit() async throws -> RateLimit? {
        let (_, response) = try await http.send(authorized(apiBase.appendingPathComponent("rate_limit")))
        return RateLimit(headers: response.headerStrings)
    }

    /// Request that downloads the asset binary. For private repos the API asset
    /// URL must be used with `Accept: application/octet-stream`; GitHub then
    /// redirects to a pre-signed URL (drop the Authorization header on redirect).
    public func downloadRequest(for asset: ReleaseAsset) -> URLRequest {
        guard asset.isGitHubAPIAsset else {
            var request = URLRequest(url: asset.downloadURL)
            request.setValue("XSign", forHTTPHeaderField: "User-Agent")
            return request
        }
        return authorized(asset.downloadURL, accept: "application/octet-stream")
    }

    static func makeInfo(_ release: Release, pattern: String) -> ReleaseInfo? {
        guard let asset = release.assets.first(where: { globMatch(pattern, $0.name) }) else { return nil }
        let version = release.tagName.hasPrefix("v") || release.tagName.hasPrefix("V")
            ? String(release.tagName.dropFirst())
            : release.tagName
        let title = release.name.flatMap { $0.isEmpty ? nil : $0 }
        return ReleaseInfo(
            id: release.tagName,
            version: version,
            title: title,
            notes: release.body,
            publishedAt: release.publishedAt,
            pageURL: release.htmlUrl,
            isPrerelease: release.prerelease,
            asset: ReleaseAsset(name: asset.name, size: asset.size, downloadURL: asset.url,
                                isGitHubAPIAsset: true, sha256: asset.sha256)
        )
    }
}

extension HTTPURLResponse {
    var headerStrings: [String: String] {
        var result: [String: String] = [:]
        for (key, value) in allHeaderFields {
            if let key = key as? String { result[key] = "\(value)" }
        }
        return result
    }
}
