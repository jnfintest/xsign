import Foundation
import SwiftUI
import UIKit
import XSignCore

/// Progress of a download/sign/install job, shown on buttons and rows.
enum JobPhase: Equatable {
    case downloading(Double)
    case preparing
    case signing
    case waitingForPrompt
    case installing
    case finished
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .finished, .failed: return false
        default: return true
        }
    }

    var label: String {
        switch self {
        case .downloading(let p): return p > 0 ? "Downloading \(Int(p * 100))%" : "Downloading…"
        case .preparing: return "Preparing…"
        case .signing: return "Signing…"
        case .waitingForPrompt: return "Confirm the install prompt"
        case .installing: return "Installing…"
        case .finished: return "Sent to iOS"
        case .failed(let message): return message
        }
    }

    var progress: Double? {
        switch self {
        case .downloading(let p): return p * 0.6
        case .preparing: return 0.65
        case .signing: return 0.75
        case .waitingForPrompt: return 0.85
        case .installing: return 0.95
        case .finished: return 1
        case .failed: return nil
        }
    }
}

enum InstallError: LocalizedError {
    case couldNotOpenInstaller
    case timedOut
    case noSSL(String)
    case missingOriginal
    case noPrompt(trusted: Bool)

    var errorDescription: String? {
        switch self {
        case .couldNotOpenInstaller: return "iOS refused to open the installer."
        case .timedOut: return "The install wasn't confirmed in time. Try again."
        case .noSSL(let reason): return "Couldn't fetch the local install certificate: \(reason)"
        case .missingOriginal: return "The original IPA is missing. Get the app again from its source."
        case .noPrompt(let trusted):
            return trusted
                ? "iOS didn't ask to install. Something on this iPhone may block local addresses (a VPN, DNS filter or content blocker). Turn it off and try again."
                : "iOS didn't ask to install because it doesn't trust XSign's install certificate yet. Open Settings › Installer in XSign and follow the steps once, then try again."
        }
    }
}

/// An app offered by one of the sources, with the source it came from.
struct CatalogEntry: Identifiable, Hashable, Sendable {
    let source: SourceRecord
    let app: CatalogApp

    var key: String { "\(source.id.uuidString)|\(app.id)" }
    var id: String { key }
}

/// A library item with a newer release waiting in its source.
struct PendingUpdate: Identifiable, Hashable {
    let item: LibraryItem
    let entry: CatalogEntry
    let release: ReleaseInfo
    var id: UUID { item.id }
}

enum AppTab: String, CaseIterable, Hashable {
    case repos, apps, home, library, settings

    var title: String { rawValue.capitalized }

    var icon: String {
        switch self {
        case .repos: return "folder.fill"
        case .apps: return "square.grid.2x2.fill"
        case .home: return "house.fill"
        case .library: return "books.vertical.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var sources: [SourceRecord] = []
    @Published private(set) var catalogs: [UUID: SourceCatalog] = [:]
    /// Search / lookup tables over `catalogs`, rebuilt off the main thread.
    @Published private(set) var index = CatalogIndex()
    /// False until the cached catalogs have been read at launch.
    @Published private(set) var catalogsLoaded = false
    @Published var library: [LibraryItem] = []
    @Published var certificates: [CertificateRecord] = []
    @Published var activeCertificateID: UUID?
    @Published var settings = AppSettings() { didSet { persist() } }
    @Published private(set) var rateLimit: RateLimit?
    @Published private(set) var phases: [String: JobPhase] = [:]
    @Published private(set) var refreshingSources: Set<UUID> = []
    @Published var sslPack: SSLPack?
    /// Whether iOS trusts the install certificate; nil until checked.
    @Published private(set) var installTrusted: Bool?
    @Published var selectedTab: AppTab = .home
    /// Set by deep links (`xsign://add?url=…`) to open the add-source sheet.
    @Published var pendingSourceInput: String?

    private var jobs: [String: Task<Void, Never>] = [:]
    private var servers: [String: InstallServer] = [:]
    private var profileServer: ProfileServer?
    /// Continuations waiting for iOS to fetch the IPA, tagged with a token so a
    /// stale timeout can't cancel a newer attempt.
    private var installWaiters: [String: (token: UUID, continuation: CheckedContinuation<Void, Error>)] = [:]
    private var isLoading = true
    private var catalogLoad: Task<Void, Never>?
    private var indexTask: Task<Void, Never>?

    init() {
        let state = StateStore.load()
        sources = state.sources
        library = state.library
        certificates = state.certificates
        activeCertificateID = state.activeCertificateID
        settings = state.settings
        rateLimit = state.rateLimit
        sslPack = SSLPack.load()
        AppPaths.clearWork()
        isLoading = false
        // A big source's cache takes a moment to read: never on the main thread.
        let sourceIDs = sources.map(\.id)
        catalogLoad = Task { [weak self] in
            let cached = await Task.detached(priority: .userInitiated) {
                StateStore.loadCatalogs(for: sourceIDs)
            }.value
            guard let self else { return }
            for (id, catalog) in cached where self.catalogs[id] == nil && self.sources.contains(where: { $0.id == id }) {
                self.catalogs[id] = catalog
            }
            await self.rebuildIndex()
            self.catalogsLoaded = true
        }
    }

    func persist() {
        guard !isLoading else { return }
        StateStore.save(PersistedState(sources: sources, library: library, certificates: certificates,
                                       activeCertificateID: activeCertificateID, settings: settings,
                                       rateLimit: rateLimit))
    }

    // MARK: - Derived data

    var activeCertificate: CertificateRecord? {
        certificates.first { $0.id == activeCertificateID } ?? certificates.first
    }

    var hasGitHubToken: Bool { !(Secrets.get(Secrets.githubTokenKey) ?? "").isEmpty }

    var isRefreshing: Bool { !refreshingSources.isEmpty }

    /// Number of apps a source offers.
    func appCount(in sourceID: UUID) -> Int { catalogs[sourceID]?.apps.count ?? 0 }

    func entry(forKey key: String) -> CatalogEntry? {
        index.entry(forKey: key)
    }

    /// Looks an app up in the raw catalog, for the moment between adding a
    /// source and its index being ready.
    private func catalogEntry(sourceID: UUID, appID: String) -> CatalogEntry? {
        guard let source = sources.first(where: { $0.id == sourceID }),
              let app = catalogs[sourceID]?.apps.first(where: { $0.id == appID }) else { return nil }
        return CatalogEntry(source: source, app: app)
    }

    /// Rebuilds the index from the current sources and catalogs. Rebuilds run
    /// one after another, so once this returns the index reflects at least
    /// the state at the time of the call.
    func rebuildIndex() async {
        let previous = indexTask
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            let sources = self.sources
            let catalogs = self.catalogs
            let built = await Task.detached(priority: .userInitiated) {
                CatalogIndex(sources: sources, catalogs: catalogs)
            }.value
            self.index = built
        }
        indexTask = task
        await task.value
    }

    private func store(_ catalog: SourceCatalog?, for sourceID: UUID) {
        catalogs[sourceID] = catalog
        StateStore.saveCatalog(catalog, for: sourceID)
    }

    func libraryItem(for entry: CatalogEntry) -> LibraryItem? {
        library.first { $0.catalogKey == entry.key }
    }

    func latestRelease(for entry: CatalogEntry) -> ReleaseInfo? {
        entry.app.latest(includeBetas: settings.includeBetaUpdates) ?? entry.app.versions.first
    }

    var pendingUpdates: [PendingUpdate] {
        library.compactMap { item in
            guard let key = item.catalogKey, let entry = entry(forKey: key),
                  let release = entry.app.latest(includeBetas: settings.includeBetaUpdates),
                  item.installed != nil, release.isUpdate(over: item.installed) else { return nil }
            return PendingUpdate(item: item, entry: entry, release: release)
        }
    }

    func hasUpdate(_ entry: CatalogEntry) -> Bool {
        guard let item = libraryItem(for: entry), item.installed != nil,
              let release = entry.app.latest(includeBetas: settings.includeBetaUpdates) else { return false }
        return release.isUpdate(over: item.installed)
    }

    func phase(for key: String) -> JobPhase? { phases[key] }

    // MARK: - Sources

    /// Fetches a source without adding it (for the add-source preview).
    func fetchCatalog(_ kind: SourceKind) async throws -> SourceCatalog {
        switch kind {
        case .github(let github):
            let (catalog, rate) = try await GitHubReleaseClient(token: Secrets.get(Secrets.githubTokenKey))
                .catalog(for: github)
            if let rate { rateLimit = rate; persist() }
            return catalog
        case .githubOwner(let owner):
            // What is already known fills in for repos that can't be read now.
            let previous = sources.first { $0.kind.matches(kind) }.flatMap { catalogs[$0.id] }
            let (catalog, rate) = try await GitHubReleaseClient(token: Secrets.get(Secrets.githubTokenKey))
                .catalog(for: owner, previous: previous)
            if let rate { rateLimit = rate; persist() }
            return catalog
        case .feed(let feed):
            return try await FeedClient(token: Secrets.get(Secrets.feedTokenKey)).catalog(for: feed)
        }
    }

    /// The source that already offers what `kind` points at: the same source,
    /// or for a repo also its owner, once the owner's catalog lists it.
    private func existingSource(for kind: SourceKind) -> SourceRecord? {
        if let same = sources.first(where: { $0.kind.matches(kind) }) { return same }
        guard case .github(let repo) = kind else { return nil }
        return sources.first { source in
            guard case .githubOwner(let owner) = source.kind, let catalog = catalogs[source.id] else { return false }
            return owner.covers(repo, in: catalog)
        }
    }

    /// An owner source lists every repo's app itself, so sources for single
    /// repos of that owner would show the same apps twice. Moves their library
    /// items over (keeping installed versions and updates) and removes them.
    /// Returns whether anything changed; the caller rebuilds the index.
    private func absorbSingleRepos(into ownerID: UUID) -> Bool {
        guard let ownerSource = sources.first(where: { $0.id == ownerID }),
              case .githubOwner(let owner) = ownerSource.kind, let catalog = catalogs[ownerID] else { return false }
        var absorbed: Set<UUID> = []
        var firstPlace: Int?
        for (place, source) in sources.enumerated() {
            guard case .github(let repo) = source.kind, owner.covers(repo, in: catalog) else { continue }
            let oldKey = "\(source.id.uuidString)|\(repo.appID)"
            // Being installed right now: the next refresh moves it.
            guard jobs[oldKey] == nil else { continue }
            let newKey = "\(ownerID.uuidString)|\(repo.appID)"
            let taken = library.contains { $0.catalogKey == newKey }
            for index in library.indices where library[index].catalogKey == oldKey {
                library[index].catalogKey = taken ? nil : newKey
                library[index].sourceName = ownerSource.name
            }
            phases[oldKey] = nil
            absorbed.insert(source.id)
            if firstPlace == nil { firstPlace = place }
        }
        guard let firstPlace else { return false }
        // Take the place of the first one, instead of the end of a long list.
        if let current = sources.firstIndex(where: { $0.id == ownerID }), current > firstPlace {
            sources.insert(sources.remove(at: current), at: firstPlace)
        }
        sources.removeAll { absorbed.contains($0.id) }
        for id in absorbed { store(nil, for: id) }
        persist()
        return true
    }

    /// Adds a source (or finds the existing one) and returns its id.
    @discardableResult
    func addSource(_ kind: SourceKind, catalog: SourceCatalog?) -> UUID {
        if let existing = existingSource(for: kind) { return existing.id }
        var record = SourceRecord(kind: kind, name: catalog?.name ?? kind.address, iconURL: catalog?.iconURL)
        if let catalog {
            store(catalog, for: record.id)
            record.lastRefreshed = Date()
            record.lastError = catalog.warning
        }
        sources.append(record)
        persist()
        _ = absorbSingleRepos(into: record.id)
        if catalog == nil {
            Task { await refresh(record.id) }
        } else {
            Task { await rebuildIndex() }
        }
        return record.id
    }

    /// Owners whose repos were added one by one, unless kept that way.
    var combinableOwners: [CombinableOwner] {
        CombinableOwner.find(in: sources).filter { !settings.separateOwners.contains($0.id) }
    }

    /// Replaces an owner's single repos with one source for all their apps.
    func combine(_ owner: CombinableOwner) async throws {
        let kind = SourceKind.githubOwner(GitHubOwnerSource(owner: owner.owner))
        addSource(kind, catalog: try await fetchCatalog(kind))
    }

    /// Paste-and-go: add the source if needed, then get one of its apps.
    func addSourceAndGet(_ kind: SourceKind, catalog: SourceCatalog, appID: String) -> String? {
        let sourceID = addSource(kind, catalog: catalog)
        guard let entry = catalogEntry(sourceID: sourceID, appID: appID) else { return nil }
        get(entry)
        return entry.key
    }

    func removeSource(_ id: UUID) {
        sources.removeAll { $0.id == id }
        store(nil, for: id)
        // Apps already in the library stay; they just stop getting updates.
        persist()
        Task { await rebuildIndex() }
    }

    func moveSources(from offsets: IndexSet, to destination: Int) {
        sources.move(fromOffsets: offsets, toOffset: destination)
        persist()
    }

    /// Fetches one source again. `reindex: false` leaves rebuilding the index
    /// to the caller (refreshAll does it once for every source).
    func refresh(_ id: UUID, reindex: Bool = true) async {
        await catalogLoad?.value
        guard let source = sources.first(where: { $0.id == id }), !refreshingSources.contains(id) else { return }
        refreshingSources.insert(id)
        defer { refreshingSources.remove(id) }
        do {
            let catalog = try await fetchCatalog(source.kind)
            // Removed while it was loading.
            guard sources.contains(where: { $0.id == id }) else { return }
            store(catalog, for: id)
            update(source: id) {
                $0.name = catalog.name
                $0.iconURL = catalog.iconURL ?? $0.iconURL
                $0.lastError = catalog.warning
                $0.lastRefreshed = Date()
            }
            let absorbed = absorbSingleRepos(into: id)
            if reindex || absorbed { await rebuildIndex() }
        } catch {
            // Stopped, not failed: the source stays as it was, and still due.
            guard !error.isCancellation else { return }
            update(source: id) {
                $0.lastError = error.localizedDescription
                $0.lastRefreshed = Date()
            }
        }
    }

    /// Refreshes every source, or with `staleAfter` only those not refreshed
    /// for that long (so coming back to the app doesn't download a huge
    /// source again every time). Returns updates that weren't pending before
    /// (used for notifications).
    @discardableResult
    func refreshAll(staleAfter: TimeInterval? = nil) async -> [PendingUpdate] {
        await catalogLoad?.value
        let before = Set(pendingUpdates.map { "\($0.item.id)|\($0.release.id)" })
        let due = sources.filter { source in
            guard let staleAfter, let last = source.lastRefreshed else { return true }
            return Date().timeIntervalSince(last) >= staleAfter
        }
        guard !due.isEmpty else { return [] }
        await withTaskGroup(of: Void.self) { group in
            for source in due {
                group.addTask { await self.refresh(source.id, reindex: false) }
            }
        }
        await rebuildIndex()
        return pendingUpdates.filter { !before.contains("\($0.item.id)|\($0.release.id)") }
    }

    /// Pull to refresh, for one source or all of them. SwiftUI cancels a
    /// pull's own task when the screen redraws, which showing the progress
    /// causes, so the work runs in a separate one.
    func pullToRefresh(_ id: UUID? = nil) async {
        let work = Task<Void, Never> {
            if let id {
                await refresh(id)
            } else {
                _ = await refreshAll()
            }
        }
        await work.value
    }

    func refreshRateLimit() async {
        if let rate = try? await GitHubReleaseClient(token: Secrets.get(Secrets.githubTokenKey)).rateLimit() {
            rateLimit = rate
            persist()
        }
    }

    private func update(source id: UUID, _ change: (inout SourceRecord) -> Void) {
        guard let index = sources.firstIndex(where: { $0.id == id }) else { return }
        change(&sources[index])
        persist()
    }

    // MARK: - Jobs

    /// Download (a specific or the newest) release of a source app, sign it
    /// and install it. Also how updates run.
    func get(_ entry: CatalogEntry, release: ReleaseInfo? = nil) {
        let key = entry.key
        guard jobs[key] == nil, let release = release ?? latestRelease(for: entry) else { return }
        start(key) { model in try await model.runGet(entry: entry, release: release) }
    }

    func update(_ pending: PendingUpdate) { get(pending.entry, release: pending.release) }

    /// iOS shows one install prompt at a time, so updates run one after another.
    /// XSign itself goes last: iOS may close it to put the new version in
    /// place, which would stop the rest.
    func updateAll() {
        let own = Bundle.main.bundleIdentifier
        let updates = pendingUpdates
        let queue = updates.filter { $0.item.bundleIdentifier != own }
            + updates.filter { $0.item.bundleIdentifier == own }
        guard !queue.isEmpty else { return }
        Task { [weak self] in
            for pending in queue {
                guard let self else { return }
                self.update(pending)
                await self.jobs[pending.entry.key]?.value
            }
        }
    }

    /// Install the signed copy again (re-signing first if the certificate changed).
    func install(_ itemID: UUID) {
        guard let item = library.first(where: { $0.id == itemID }), jobs[item.jobKey] == nil else { return }
        let needsSigning = !item.hasSignedCopy || item.signedCertificateID != activeCertificate?.id
        start(item.jobKey) { model in
            if needsSigning {
                try await model.signAndInstall(itemID: itemID, release: item.originalRelease)
            } else {
                try await model.serve(itemID: itemID, release: item.originalRelease)
            }
        }
    }

    /// Sign the original IPA again with the active certificate, then install.
    func resign(_ itemID: UUID) {
        guard let item = library.first(where: { $0.id == itemID }), jobs[item.jobKey] == nil else { return }
        start(item.jobKey) { model in try await model.signAndInstall(itemID: itemID, release: item.originalRelease) }
    }

    func cancel(_ key: String) {
        jobs[key]?.cancel()
        jobs[key] = nil
        installWaiters.removeValue(forKey: key)?.continuation.resume(throwing: CancellationError())
        servers.removeValue(forKey: key)?.stop()
        phases[key] = nil
    }

    func dismissPhase(_ key: String) {
        if phases[key]?.isBusy == false { phases[key] = nil }
    }

    private func start(_ key: String, _ work: @escaping @MainActor (AppModel) async throws -> Void) {
        phases[key] = .preparing
        jobs[key] = Task { [weak self] in
            guard let self else { return }
            do {
                try await work(self)
            } catch is CancellationError {
                self.phases[key] = nil
            } catch {
                self.servers.removeValue(forKey: key)?.stop()
                self.phases[key] = .failed(error.localizedDescription)
                Haptics.error()
            }
            self.jobs[key] = nil
        }
    }

    private func runGet(entry: CatalogEntry, release: ReleaseInfo) async throws {
        let key = entry.key
        guard let certificate = activeCertificate else { throw SigningError.noCertificate }
        _ = try Signer.credentials(for: certificate)

        phases[key] = .downloading(0)
        let request: URLRequest
        switch entry.source.kind {
        case .github, .githubOwner:
            request = GitHubReleaseClient(token: Secrets.get(Secrets.githubTokenKey)).downloadRequest(for: release.asset)
        case .feed(let feed):
            var r = URLRequest(url: release.asset.downloadURL)
            if feed.useToken, let token = Secrets.get(Secrets.feedTokenKey), !token.isEmpty {
                r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            request = r
        }
        let work = AppPaths.newWorkDirectory()
        defer { try? FileManager.default.removeItem(at: work) }
        let downloaded = try await Downloader.download(
            request, to: work.appendingPathComponent("download.ipa"),
            expectedSize: release.asset.size, sha256: release.asset.sha256
        ) { [weak self] progress in
            Task { @MainActor in
                guard let self, case .downloading = self.phases[key] else { return }
                self.phases[key] = .downloading(progress)
            }
        }
        try Task.checkCancellation()

        // Store the original in the library (replacing an older one).
        phases[key] = .preparing
        let existing = libraryItem(for: entry)
        let itemID = existing?.id ?? UUID()
        let info = try await Task.detached(priority: .userInitiated) { () -> (IPAPackage, String?) in
            let package = try IPAPackage.extract(ipa: downloaded, into: work.appendingPathComponent("peek"))
            return (package, package.cacheIcon(named: itemID.uuidString))
        }.value

        var item = existing ?? LibraryItem(id: itemID, name: entry.app.name, bundleIdentifier: info.0.bundleIdentifier,
                                           version: info.0.version, addedAt: Date())
        try FileManager.default.createDirectory(at: item.directory, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: item.signedURL.path) {
            try? FileManager.default.removeItem(at: item.signedURL)
        }
        if FileManager.default.fileExists(atPath: item.originalURL.path) {
            try FileManager.default.removeItem(at: item.originalURL)
        }
        try FileManager.default.moveItem(at: downloaded, to: item.originalURL)

        item.catalogKey = entry.key
        item.sourceName = entry.source.name
        item.name = entry.app.name
        item.bundleIdentifier = info.0.bundleIdentifier
        item.version = info.0.version
        item.build = info.0.build
        item.fileSize = (try? item.originalURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        item.iconFileName = info.1 ?? item.iconFileName
        item.originalRelease = release
        item.signedAt = nil
        upsert(item)

        try await signAndInstall(itemID: item.id, release: release)
    }

    /// Unpack the item's original IPA, sign it, keep the signed copy, install.
    private func signAndInstall(itemID: UUID, release: ReleaseInfo?) async throws {
        guard let item = library.first(where: { $0.id == itemID }) else { return }
        let key = item.jobKey
        guard let certificate = activeCertificate else { throw SigningError.noCertificate }
        let credentials = try Signer.credentials(for: certificate)
        guard FileManager.default.fileExists(atPath: item.originalURL.path) else { throw InstallError.missingOriginal }

        phases[key] = .preparing
        let work = AppPaths.newWorkDirectory()
        defer { try? FileManager.default.removeItem(at: work) }
        let original = item.originalURL
        let signedURL = item.signedURL
        let unpacked = try await Task.detached(priority: .userInitiated) {
            try IPAPackage.extract(ipa: original, into: work.appendingPathComponent("unpacked", isDirectory: true))
        }.value
        try Task.checkCancellation()

        phases[key] = .signing
        let bundleID = try await Task.detached(priority: .userInitiated) { () -> String in
            var package = unpacked
            // Every app keeps its own bundle ID: iOS ties its data to it.
            let bundleID = try Signer.sign(&package, with: credentials, bundleIdentifierOverride: nil)
            try package.repackage(to: signedURL)
            return bundleID
        }.value
        try Task.checkCancellation()

        modify(itemID) {
            $0.signedBundleIdentifier = bundleID
            $0.signedCertificateID = certificate.id
            $0.signedCertificateName = certificate.name
            $0.signedAt = Date()
        }
        try await serve(itemID: itemID, release: release)
    }

    /// Serve the item's signed IPA to the iOS installer and wait for it.
    private func serve(itemID: UUID, release: ReleaseInfo?) async throws {
        guard let item = library.first(where: { $0.id == itemID }) else { return }
        let key = item.jobKey
        let ssl = try await ensureSSLPack()

        phases[key] = .waitingForPrompt
        let icon = item.iconFileName.flatMap { UIImage(contentsOfFile: AppPaths.icons.appendingPathComponent($0).path) }
        let server = try InstallServer(
            ipa: item.signedURL,
            bundleIdentifier: item.signedBundleIdentifier ?? item.bundleIdentifier,
            version: item.version,
            title: item.name,
            icon: icon,
            ssl: ssl
        ) { [weak self] event in
            Task { @MainActor in self?.handle(event, key: key) }
        }
        try server.start()
        servers[key] = server

        // iOS fetches the manifest before it shows its prompt. If it doesn't
        // within a few seconds, that name didn't work: try the next one.
        var asked = false
        for index in SSLPack.hostnames.indices where !asked {
            guard await server.openInstaller(hostIndex: index) else {
                servers.removeValue(forKey: key)?.stop()
                throw InstallError.couldNotOpenInstaller
            }
            for _ in 0..<24 where !server.manifestFetched.isSet {
                try await Task.sleep(nanoseconds: 500_000_000)
            }
            asked = server.manifestFetched.isSet
        }
        guard asked else {
            servers.removeValue(forKey: key)?.stop()
            await refreshInstallTrust()
            throw InstallError.noPrompt(trusted: installTrusted ?? false)
        }

        // Wait until iOS has pulled the IPA (or give up after 10 minutes).
        let token = UUID()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            installWaiters[key] = (token, continuation)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 600 * 1_000_000_000)
                guard let self, self.installWaiters[key]?.token == token else { return }
                self.installWaiters.removeValue(forKey: key)?.continuation.resume(throwing: InstallError.timedOut)
            }
        }

        modify(itemID) { item in
            if let release {
                item.installed = InstalledRecord(releaseID: release.id, releaseVersion: release.version,
                                                 bundleVersion: item.version, build: item.build ?? release.build)
            } else {
                item.installed = InstalledRecord(releaseID: "local:\(item.version)", releaseVersion: item.version,
                                                 bundleVersion: item.version, build: item.build)
            }
        }
        phases[key] = .finished
        Haptics.success()

        // Give iOS a moment before tearing the server down.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20 * 1_000_000_000)
            self?.servers.removeValue(forKey: key)?.stop()
            if self?.phases[key] == .finished { self?.phases[key] = nil }
        }
    }

    private func handle(_ event: InstallServer.Event, key: String) {
        switch event {
        case .manifestRequested:
            break
        case .payloadStarted:
            phases[key] = .installing
        case .payloadSent:
            installWaiters.removeValue(forKey: key)?.continuation.resume()
        case .failed(let error):
            installWaiters.removeValue(forKey: key)?.continuation.resume(throwing: error)
        }
    }

    // MARK: - Library

    private func upsert(_ item: LibraryItem) {
        if let index = library.firstIndex(where: { $0.id == item.id }) {
            library[index] = item
        } else {
            library.insert(item, at: 0)
        }
        persist()
    }

    private func modify(_ id: UUID, _ change: (inout LibraryItem) -> Void) {
        guard let index = library.firstIndex(where: { $0.id == id }) else { return }
        change(&library[index])
        persist()
    }

    /// Mark what is on the phone when it was installed some other way.
    func markInstalled(_ entry: CatalogEntry, release: ReleaseInfo) {
        if let item = libraryItem(for: entry) {
            modify(item.id) {
                $0.installed = InstalledRecord(releaseID: release.id, releaseVersion: release.version, build: release.build)
            }
        } else {
            // Track it without an IPA yet; the next update downloads one.
            var item = LibraryItem(id: UUID(), name: entry.app.name,
                                   bundleIdentifier: entry.app.bundleIdentifier ?? "", version: release.version,
                                   addedAt: Date())
            item.catalogKey = entry.key
            item.sourceName = entry.source.name
            item.build = release.build
            item.installed = InstalledRecord(releaseID: release.id, releaseVersion: release.version, build: release.build)
            upsert(item)
        }
    }

    func importIPA(from url: URL) async throws {
        let id = UUID()
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        var item = LibraryItem(id: id, name: url.deletingPathExtension().lastPathComponent, bundleIdentifier: "",
                               version: "", addedAt: Date())
        let directory = item.directory
        let original = item.originalURL
        let peek = try await Task.detached(priority: .userInitiated) { () -> (String, String, String, String?, String?, Int64?) in
            let fm = FileManager.default
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try fm.copyItem(at: url, to: original)
            let work = AppPaths.newWorkDirectory()
            defer { try? fm.removeItem(at: work) }
            let package = try IPAPackage.extract(ipa: original, into: work)
            let size = (try? original.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            return (package.displayName, package.bundleIdentifier, package.version, package.build,
                    package.cacheIcon(named: id.uuidString), size)
        }.value
        item.name = peek.0
        item.bundleIdentifier = peek.1
        item.version = peek.2
        item.build = peek.3
        item.iconFileName = peek.4
        item.fileSize = peek.5
        upsert(item)
    }

    /// Download an .ipa from a direct link into the Library (no source).
    func importIPA(fromRemote url: URL, onProgress: @escaping (Double) -> Void) async throws {
        let work = AppPaths.newWorkDirectory()
        defer { try? FileManager.default.removeItem(at: work) }
        var request = URLRequest(url: url)
        request.setValue("XSign", forHTTPHeaderField: "User-Agent")
        let name = url.pathExtension.lowercased() == "ipa" ? url.lastPathComponent : "download.ipa"
        let file = try await Downloader.download(request, to: work.appendingPathComponent(name)) { progress in
            Task { @MainActor in onProgress(progress) }
        }
        try await importIPA(from: file)
    }

    func deleteLibraryItem(_ id: UUID) {
        guard let item = library.first(where: { $0.id == id }) else { return }
        cancel(item.jobKey)
        try? FileManager.default.removeItem(at: item.directory)
        if let icon = item.iconFileName { try? FileManager.default.removeItem(at: AppPaths.icons.appendingPathComponent(icon)) }
        library.removeAll { $0.id == id }
        persist()
    }

    /// File to hand to the share sheet: the signed copy, else the original.
    func shareURL(for item: LibraryItem) -> URL? {
        let fm = FileManager.default
        if item.hasSignedCopy { return item.signedURL }
        return fm.fileExists(atPath: item.originalURL.path) ? item.originalURL : nil
    }

    // MARK: - SSL

    func ensureSSLPack() async throws -> SSLPack {
        if let sslPack, !sslPack.isExpired { return sslPack }
        return try await newSSLPack()
    }

    /// Makes a new install certificate. iOS has to be told to trust it again.
    @discardableResult
    func newSSLPack() async throws -> SSLPack {
        do {
            let pack = try await Task.detached(priority: .userInitiated) { try SSLPack.generate() }.value
            sslPack = pack
            installTrusted = false
            return pack
        } catch {
            throw InstallError.noSSL(error.localizedDescription)
        }
    }

    func refreshInstallTrust() async {
        guard let pack = sslPack else { installTrusted = false; return }
        installTrusted = await Task.detached(priority: .utility) { pack.isTrusted() }.value
    }

    /// Starts serving the trust profile and returns the address Safari opens.
    func startTrustProfileServer() async throws -> URL {
        let pack = try await ensureSSLPack()
        profileServer?.stop()
        let server = ProfileServer(profile: try pack.mobileconfig())
        try server.start()
        profileServer = server
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300 * 1_000_000_000)
            if self?.profileServer === server { self?.profileServer = nil }
            server.stop()
        }
        return server.url
    }

    // MARK: - Certificates

    func importCertificate(p12Data: Data, profileData: Data, password: String) throws {
        let commonName = try Signer.validateP12(p12Data, password: password)
        let profile = try ProvisioningProfile.parse(profileData)

        let record = CertificateRecord(
            id: UUID(),
            name: commonName ?? profile.name,
            teamName: profile.teamName,
            teamIdentifier: profile.teamIdentifier,
            applicationIdentifier: profile.applicationIdentifier,
            expirationDate: profile.expirationDate,
            deviceCount: profile.deviceCount,
            importedAt: Date()
        )
        try FileManager.default.createDirectory(at: record.directory, withIntermediateDirectories: true)
        try p12Data.write(to: record.p12URL, options: .completeFileProtectionUntilFirstUserAuthentication)
        try profileData.write(to: record.profileURL, options: .completeFileProtectionUntilFirstUserAuthentication)
        Secrets.set(password, for: record.passwordKey)

        certificates.append(record)
        if activeCertificateID == nil { activeCertificateID = record.id }
        persist()
    }

    func selectCertificate(_ id: UUID) {
        activeCertificateID = id
        persist()
    }

    func deleteCertificate(_ id: UUID) {
        guard let record = certificates.first(where: { $0.id == id }) else { return }
        try? FileManager.default.removeItem(at: record.directory)
        Secrets.set(nil, for: record.passwordKey)
        certificates.removeAll { $0.id == id }
        if activeCertificateID == id { activeCertificateID = certificates.first?.id }
        persist()
    }

    // MARK: - Deep links

    /// `xsign://add?url=<source>` opens the add-source sheet;
    /// `xsign://update?bundle=<id>` updates that app. Opened .ipa files are imported.
    func handle(url: URL) {
        if url.isFileURL {
            if url.pathExtension.lowercased() == "ipa" {
                selectedTab = .library
                Task { try? await importIPA(from: url) }
            }
            return
        }
        guard url.scheme == "xsign" else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        switch url.host {
        case "add":
            if let source = items.first(where: { $0.name == "url" })?.value {
                selectedTab = .repos
                pendingSourceInput = source
            }
        case "update":
            selectedTab = .home
            let bundle = items.first { $0.name == "bundle" }?.value
            if let pending = pendingUpdates.first(where: {
                $0.item.bundleIdentifier == bundle || $0.item.signedBundleIdentifier == bundle
            }) {
                update(pending)
            }
        default:
            break
        }
    }

    private func readSecurityScoped(_ url: URL) throws -> Data {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        return try Data(contentsOf: url)
    }
}

enum Haptics {
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func error() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
}
