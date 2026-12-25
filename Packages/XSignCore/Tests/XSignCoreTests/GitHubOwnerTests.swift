import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import XSignCore

final class GitHubOwnerTests: XCTestCase {
    /// Answers "path" or "path?page=N" routes and records what was asked.
    final class StubHTTP: HTTPClient, @unchecked Sendable {
        private let routes: [String: (Int, String)]
        private let lock = NSLock()
        private var log: [URLRequest] = []

        init(_ routes: [String: (Int, String)]) { self.routes = routes }

        var requests: [URLRequest] { lock.withLock { log } }
        var paths: [String] { requests.map { $0.url!.path } }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            lock.withLock { log.append(request) }
            let url = request.url!
            let page = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "page" }?.value ?? "1"
            let (status, body) = routes["\(url.path)?page=\(page)"] ?? (page == "1" ? routes[url.path] : nil)
                ?? (404, #"{"message":"Not Found"}"#)
            let headers = ["X-RateLimit-Limit": "5000", "X-RateLimit-Remaining": "4990", "X-RateLimit-Reset": "1800000000"]
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!)
        }
    }

    static func repo(_ name: String, owner: String = "Octocat", pushed: String = "2026-11-01T00:00:00Z",
                     disabled: Bool = false) -> String {
        """
        {"name":"\(name)","description":"About \(name)","pushed_at":"\(pushed)","disabled":\(disabled),
         "owner":{"login":"\(owner)","avatar_url":"https://avatars.example/o.png"}}
        """
    }

    static func list(_ repos: [String]) -> (Int, String) { (200, "[\(repos.joined(separator: ","))]") }

    static func releases(_ tag: String, asset: String = "App.ipa") -> (Int, String) {
        (200, """
        [{"tag_name":"\(tag)","name":"","body":"","draft":false,"prerelease":false,"published_at":"2026-11-10T00:00:00Z",
          "html_url":null,"assets":[{"id":1,"name":"\(asset)","size":1,"url":"https://api.github.com/a/1","browser_download_url":null}]}]
        """)
    }

    static func app(_ repo: String, version: String) -> CatalogApp {
        CatalogApp(id: "github:octocat/\(repo)", name: repo, versions: [
            ReleaseInfo(id: "v\(version)", version: version,
                        asset: ReleaseAsset(name: "App.ipa", size: 1, downloadURL: URL(string: "https://x.example/1")!,
                                            isGitHubAPIAsset: true))
        ])
    }

    let owner = GitHubOwnerSource(owner: "octocat")

    func testListsPublicAndPrivateReposThatShipAnIPA() async throws {
        let http = StubHTTP([
            "/user/repos": Self.list([
                Self.repo("secret", pushed: "2026-11-03T00:00:00Z"),
                Self.repo("notes", pushed: "2026-11-02T00:00:00Z"),
                Self.repo("other", owner: "somebody"),
                Self.repo("Open", pushed: "2026-11-01T00:00:00Z"),
            ]),
            "/users/octocat/repos": Self.list([
                Self.repo("Open", pushed: "2026-11-01T00:00:00Z"), Self.repo("web", pushed: "2026-11-04T00:00:00Z"),
                Self.repo("blocked", disabled: true),
            ]),
            "/repos/Octocat/secret/releases": Self.releases("v2.0"),
            "/repos/Octocat/Open/releases": Self.releases("v1.0"),
            "/repos/Octocat/notes/releases": (200, "[]"),
            "/repos/Octocat/web/releases": Self.releases("v3.0", asset: "site.zip"),
        ])
        let (catalog, rate) = try await GitHubReleaseClient(token: "tkn", http: http).catalog(for: owner)

        XCTAssertEqual(catalog.name, "Octocat")
        XCTAssertEqual(catalog.iconURL?.absoluteString, "https://avatars.example/o.png")
        // Most recently updated first, and only repos with an .ipa.
        XCTAssertEqual(catalog.apps.map(\.id), ["github:octocat/secret", "github:octocat/open"])
        XCTAssertEqual(catalog.apps.map(\.name), ["secret", "Open"])
        XCTAssertEqual(catalog.apps[0].developer, "Octocat")
        XCTAssertEqual(catalog.apps[0].summary, "About secret")
        XCTAssertEqual(catalog.apps[0].versions.map(\.version), ["2.0"])
        XCTAssertNil(catalog.warning)
        XCTAssertEqual(rate?.remaining, 4990)
        // Each repo is asked once; other owners' and disabled repos never.
        XCTAssertEqual(http.paths.filter { $0.hasSuffix("/releases") }.count, 4)
        XCTAssertTrue(http.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer tkn" })
    }

    func testReadsEveryPageOfTheTokensRepos() async throws {
        let http = StubHTTP([
            "/user/repos?page=1": Self.list((0..<100).map { Self.repo("r\($0)", owner: "somebody") }),
            "/user/repos?page=2": Self.list([Self.repo("secret")]),
            "/users/octocat/repos": Self.list([]),
            "/repos/Octocat/secret/releases": Self.releases("v1.0"),
        ])
        let (catalog, _) = try await GitHubReleaseClient(token: "tkn", http: http).catalog(for: owner)
        XCTAssertEqual(catalog.apps.map(\.id), ["github:octocat/secret"])
    }

    func testWithoutATokenChecksFewerReposAndKeepsKnownApps() async throws {
        // 40 repos, newest first: repo0 … repo39.
        let repos = (0..<40).map { Self.repo("repo\($0)", pushed: String(format: "2026-11-01T00:%02d:00Z", 59 - $0)) }
        var routes = ["/users/octocat/repos": Self.list(repos)]
        for i in 0..<40 { routes["/repos/Octocat/repo\(i)/releases"] = Self.releases("v1.\(i)") }
        let http = StubHTTP(routes)
        let previous = SourceCatalog(name: "Octocat", apps: [Self.app("repo35", version: "0.9"), Self.app("gone", version: "1.0")])
        let (catalog, _) = try await GitHubReleaseClient(token: nil, http: http).catalog(for: owner, previous: previous)

        XCTAssertFalse(http.paths.contains("/user/repos"))
        XCTAssertEqual(http.paths.filter { $0.hasSuffix("/releases") }.count, 30)
        // Past the limit, an app seen before stays as it was. Deleted repos don't.
        XCTAssertEqual(catalog.apps.count, 31)
        XCTAssertEqual(catalog.apps.last?.id, "github:octocat/repo35")
        XCTAssertEqual(catalog.apps.last?.versions.map(\.version), ["0.9"])
    }

    func testOneFailingRepoKeepsItsLastKnownAppAndTheOthers() async throws {
        let http = StubHTTP([
            "/user/repos": Self.list([]),
            "/users/octocat/repos": Self.list([Self.repo("good"), Self.repo("bad"), Self.repo("worse")]),
            "/repos/Octocat/good/releases": Self.releases("v2.0"),
            "/repos/Octocat/bad/releases": (500, #"{"message":"Oops"}"#),
            "/repos/Octocat/worse/releases": (500, #"{"message":"Oops"}"#),
        ])
        let previous = SourceCatalog(name: "Octocat", apps: [Self.app("good", version: "1.0"), Self.app("bad", version: "1.0")])
        let (catalog, _) = try await GitHubReleaseClient(token: "tkn", http: http).catalog(for: owner, previous: previous)

        XCTAssertEqual(Dictionary(uniqueKeysWithValues: catalog.apps.map { ($0.id, $0.versions[0].version) }),
                       ["github:octocat/good": "2.0", "github:octocat/bad": "1.0"])
        let warning = try XCTUnwrap(catalog.warning)
        XCTAssertTrue(warning.contains("2 of 3"), warning)
        XCTAssertTrue(warning.contains("Oops"), warning)
    }

    func testFailsWhenNoRepoCouldBeRead() async {
        let http = StubHTTP([
            "/users/octocat/repos": Self.list([Self.repo("bad")]),
            "/repos/Octocat/bad/releases": (500, #"{"message":"Oops"}"#),
        ])
        await assertThrows(.http(500, "Oops")) {
            _ = try await GitHubReleaseClient(token: nil, http: http).catalog(for: self.owner)
        }
    }

    func testUnknownOwner() async {
        await assertThrows(.notFound("GitHub owner octocat")) {
            _ = try await GitHubReleaseClient(token: nil, http: StubHTTP([:])).catalog(for: self.owner)
        }
    }

    func testRejectedTokenIsReported() async {
        let http = StubHTTP([
            "/user/repos": (401, #"{"message":"Bad credentials"}"#),
            "/users/octocat/repos": (401, #"{"message":"Bad credentials"}"#),
        ])
        await assertThrows(.unauthorized) {
            _ = try await GitHubReleaseClient(token: "tkn", http: http).catalog(for: self.owner)
        }
    }

    func testTokenThatCannotListReposStillShowsPublicOnes() async throws {
        let http = StubHTTP([
            "/user/repos": (403, #"{"message":"Resource not accessible"}"#),
            "/users/octocat/repos": Self.list([Self.repo("open")]),
            "/repos/Octocat/open/releases": Self.releases("v1.0"),
        ])
        let (catalog, _) = try await GitHubReleaseClient(token: "tkn", http: http).catalog(for: owner)
        XCTAssertEqual(catalog.apps.map(\.id), ["github:octocat/open"])
    }

    func testOwnerCoversOnlyReposItLists() {
        let catalog = SourceCatalog(name: "Octocat", apps: [Self.app("myapp", version: "1.0")])
        XCTAssertTrue(owner.covers(GitHubSource(owner: "OctoCat", repo: "MyApp"), in: catalog))
        XCTAssertFalse(owner.covers(GitHubSource(owner: "octocat", repo: "unlisted"), in: catalog))
        XCTAssertFalse(owner.covers(GitHubSource(owner: "somebody", repo: "myapp"), in: catalog))
        XCTAssertFalse(owner.covers(GitHubSource(owner: "octocat", repo: "myapp", assetPattern: "*-beta.ipa"), in: catalog))
    }

    func testFindsOwnersWhoseReposWereAddedOneByOne() {
        func repo(_ owner: String, _ name: String) -> SourceRecord {
            SourceRecord(kind: .github(GitHubSource(owner: owner, repo: name)), name: name)
        }
        let feed = SourceRecord(kind: .feed(FeedSource(url: URL(string: "https://x.example/a.json")!)), name: "Feed")
        let sources = [repo("octocat", "one"), feed, repo("somebody", "solo"), repo("OctoCat", "two")]
        XCTAssertEqual(CombinableOwner.find(in: sources), [CombinableOwner(owner: "octocat", repos: ["one", "two"])])
        // Nothing to suggest once the owner is a source, even if a repo it doesn't list is left.
        let added = SourceRecord(kind: .githubOwner(GitHubOwnerSource(owner: "Octocat")), name: "Octocat")
        XCTAssertEqual(CombinableOwner.find(in: sources + [added]), [])
    }

    func testMatchingIgnoresCaseInGitHubNames() {
        XCTAssertTrue(SourceKind.githubOwner(owner).matches(.githubOwner(GitHubOwnerSource(owner: "OctoCat"))))
        XCTAssertTrue(SourceKind.github(GitHubSource(owner: "o", repo: "R")).matches(.github(GitHubSource(owner: "O", repo: "r"))))
        XCTAssertFalse(SourceKind.githubOwner(owner).matches(.github(GitHubSource(owner: "octocat", repo: "r"))))
    }

    func testAppAddressNamesItsRepo() {
        var app = Self.app("MyApp", version: "1.0")
        app.developer = "Octocat"
        XCTAssertEqual(SourceKind.githubOwner(owner).address(of: app), "github.com/Octocat/MyApp")
        XCTAssertEqual(SourceKind.github(GitHubSource(owner: "o", repo: "r")).address(of: app), "github.com/o/r")
    }

    /// Sources and catalogs saved by earlier versions must keep loading.
    func testReadsDataSavedByEarlierVersions() throws {
        let kind = #"{"github":{"_0":{"owner":"o","repo":"r","assetPattern":"*.ipa"}}}"#
        XCTAssertEqual(try JSONDecoder().decode(SourceKind.self, from: Data(kind.utf8)), .github(GitHubSource(owner: "o", repo: "r")))
        let catalog = try JSONDecoder().decode(SourceCatalog.self, from: Data(#"{"name":"n","apps":[]}"#.utf8))
        XCTAssertNil(catalog.warning)
        let saved = SourceKind.githubOwner(owner)
        XCTAssertEqual(try JSONDecoder().decode(SourceKind.self, from: JSONEncoder().encode(saved)), saved)
    }

    private func assertThrows(_ expected: SourceError, _ work: () async throws -> Void,
                              file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await work()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? SourceError, expected, file: file, line: line)
        }
    }
}
