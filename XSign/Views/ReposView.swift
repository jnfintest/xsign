import SwiftUI
import XSignCore

/// The sources XSign pulls apps from: GitHub owners, GitHub repos and JSON sources.
struct ReposView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showingAdd = false
    @State private var addInput = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ScreenHeader(title: "Repos", detail: headerDetail) {
                        if !model.sources.isEmpty { RefreshButton() }
                        CircleButton(systemImage: "plus", label: "Add source", prominent: true) {
                            addInput = ""
                            showingAdd = true
                        }
                    }

                    if model.sources.isEmpty {
                        emptyState
                    } else {
                        ForEach(model.combinableOwners) { CombineCard(owner: $0) }
                        RowList(items: model.sources, inset: 70) { source in
                            NavigationLink(value: source.id) { SourceRow(source: source) }
                                .buttonStyle(.plain)
                                .contextMenu { menu(for: source) }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            .refreshable { await model.pullToRefresh() }
            .screen()
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: UUID.self) { SourceDetailView(sourceID: $0) }
            .navigationDestination(for: CatalogEntry.self) { CatalogAppDetailView(entryKey: $0.key) }
            .sheet(isPresented: $showingAdd) { AddSourceView(initialInput: addInput) }
            .onChange(of: model.pendingSourceInput) { input in
                guard let input else { return }
                addInput = input
                model.pendingSourceInput = nil
                showingAdd = true
            }
        }
    }

    /// "7 sources · updated 2 min. ago"
    private var headerDetail: String? {
        guard !model.sources.isEmpty else { return nil }
        let count = model.sources.count.counted("source")
        if model.isRefreshing { return "\(count) · refreshing…" }
        guard let last = model.sources.compactMap(\.lastRefreshed).max() else { return count }
        return "\(count) · updated \(last.relative)"
    }

    private var emptyState: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: "folder.badge.plus").font(.largeTitle).foregroundStyle(Theme.accentText)
                Text("No sources yet").font(.title3.bold())
                Text("Add a GitHub owner to get every app they publish, a single GitHub repository, or any AltStore / Feather-style source URL. Browse and search their apps under Apps.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                WideButton(title: "Add Source") { showingAdd = true }
            }
        }
    }

    @ViewBuilder
    private func menu(for source: SourceRecord) -> some View {
        Button { Task { await model.refresh(source.id) } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
        Button { UIPasteboard.general.string = source.kind.address } label: { Label("Copy Address", systemImage: "doc.on.doc") }
        Button(role: .destructive) { model.removeSource(source.id) } label: { Label("Remove", systemImage: "trash") }
    }
}

/// Offers to replace an owner's repos, added one by one, with one source.
struct CombineCard: View {
    @EnvironmentObject private var model: AppModel
    let owner: CombinableOwner
    @State private var combining = false
    @State private var error: String?

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(owner.repos.count) sources are repos of \(owner.owner)").font(.body.weight(.semibold))
                    Text("One source can list every app \(owner.owner) publishes, including new ones. Your apps keep their updates.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let error {
                    Text(error).font(.footnote).foregroundStyle(Theme.warn)
                }
                HStack(spacing: 8) {
                    WideButton(title: combining ? "Combining…" : "Combine") { combine() }
                    WideButton(title: "Keep Separate", prominent: false) { model.settings.separateOwners.insert(owner.id) }
                }
                .disabled(combining)
            }
        }
    }

    private func combine() {
        combining = true
        error = nil
        Task {
            defer { combining = false }
            do {
                try await model.combine(owner)
                Haptics.success()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// One source: how many apps it has, or what went wrong and a way to retry.
struct SourceRow: View {
    @EnvironmentObject private var model: AppModel
    let source: SourceRecord

    var body: some View {
        let refreshing = model.refreshingSources.contains(source.id)
        HStack(spacing: 12) {
            AppIconView(name: source.name, iconURL: source.iconURL, size: 44)
            VStack(alignment: .leading, spacing: 1) {
                Text(source.name).font(.body.weight(.medium)).lineLimit(1)
                if let error = source.lastError, !refreshing {
                    Text(error).font(.footnote).foregroundStyle(Theme.warn).lineLimit(2)
                } else {
                    Text(source.kind.address)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if refreshing || !model.catalogsLoaded {
                ProgressView()
            } else if source.lastError != nil {
                ActionPill(title: "Retry") { Task { await model.refresh(source.id) } }
            } else {
                let count = model.appCount(in: source.id)
                Text(count.formatted())
                    .font(.system(.body, design: .rounded).weight(.bold))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .accessibilityLabel(count.counted("app"))
            }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .frame(minHeight: 50)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }
}

/// Apps offered by one source, searchable and loaded a page at a time.
struct SourceDetailView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let sourceID: UUID
    @State private var confirmRemove = false
    @State private var search = ""

    var body: some View {
        ScrollView {
            if let source = model.sources.first(where: { $0.id == sourceID }) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 14) {
                        AppIconView(name: source.name, iconURL: source.iconURL, size: 64)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(source.name).font(.title2.bold())
                            Text(source.kind.address).font(.footnote).foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            if model.refreshingSources.contains(sourceID) {
                                Text("Refreshing…").font(.footnote).foregroundStyle(Theme.accentText)
                            } else if let refreshed = source.lastRefreshed {
                                Text("Updated \(refreshed.relative)").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let error = source.lastError {
                        Card { Label(error, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Theme.warn) }
                    }
                    if let about = explanation(source.kind) {
                        Card { Text(about).font(.footnote).foregroundStyle(.secondary) }
                    }
                    if model.appCount(in: sourceID) > 1 {
                        SearchField(prompt: "Search \(source.name)", text: $search)
                    }
                    if model.catalogsLoaded {
                        CatalogResultsList(query: search.trimmingCharacters(in: .whitespaces), sourceID: sourceID)
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 16)
                    }
                }
                .padding(16)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await model.pullToRefresh(sourceID) }
        .screen()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { Task { await model.refresh(sourceID) } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    if let source = model.sources.first(where: { $0.id == sourceID }) {
                        Button { UIPasteboard.general.string = source.kind.address } label: {
                            Label("Copy Address", systemImage: "doc.on.doc")
                        }
                    }
                    Button(role: .destructive) { confirmRemove = true } label: { Label("Remove Source", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .confirmationDialog("Remove this source?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                model.removeSource(sourceID)
                dismiss()
            }
        } message: {
            Text("Apps you already got stay in your Library, but stop getting updates.")
        }
    }

    private func explanation(_ kind: SourceKind) -> String? {
        let betas = "Pre-releases are listed as betas and only count as updates if Settings › Updates allows betas."
        switch kind {
        case .github:
            return "XSign reads this repository's releases. The newest release with an .ipa is the current version. \(betas)"
        case .githubOwner:
            let limit = model.hasGitHubToken
                ? "the \(GitHubReleaseClient.ownerRepoLimit) most recently updated repositories, including private ones your token can read"
                : "the \(GitHubReleaseClient.ownerRepoLimitWithoutToken) most recently updated public repositories. Private ones need a token (Settings › GitHub)"
            return "Every repository with an .ipa in its releases is listed as an app. New ones appear on the next refresh. XSign checks \(limit). \(betas)"
        case .feed:
            return nil
        }
    }
}

/// Paste an address, preview what it offers, add it.
struct AddSourceView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var input: String
    @State private var checking = false
    @State private var preview: SourceCatalog?
    @State private var previewKind: SourceKind?
    @State private var error: String?
    @State private var useFeedToken = false
    /// Catalog keys of apps started from this sheet, to show their progress.
    @State private var startedKeys: [String: String] = [:]

    private static let previewLimit = 10

    init(initialInput: String = "") {
        _input = State(initialValue: initialInput)
    }

    private var parsed: SourceKind? {
        guard var kind = SourceKind.parse(input) else { return nil }
        if case .feed(var feed) = kind {
            feed.useToken = useFeedToken
            kind = .feed(feed)
        }
        return kind
    }

    private var isFeed: Bool {
        if case .feed = parsed { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Paste the address of a GitHub owner to get every app they publish in their releases, now and later. A single GitHub repository or an AltStore / Feather-style source works too.")
                                .font(.subheadline)
                            Text("Private repos need a GitHub token (Settings › GitHub). Pre-releases are included and marked as betas.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }

                    SectionLabel("Address")
                    Card {
                        VStack(alignment: .leading, spacing: 12) {
                            TextField("github.com/owner, github.com/owner/repo or https://…/source.json", text: $input, axis: .vertical)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .padding(12)
                                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .onChange(of: input) { _ in preview = nil; error = nil }
                            HStack {
                                PasteButton(payloadType: String.self) { strings in
                                    if let first = strings.first { input = first }
                                }
                                .labelStyle(.titleAndIcon)
                                .buttonBorderShape(.capsule)
                                Spacer()
                                if let parsed {
                                    Chip(text: parsed.kindLabel, systemImage: "checkmark", tint: Theme.good)
                                } else if !input.isEmpty {
                                    Chip(text: "Not an address", tint: Theme.warn)
                                }
                            }
                            if isFeed {
                                Toggle("Send homelab token", isOn: $useFeedToken)
                                    .font(.subheadline)
                                    .onChange(of: useFeedToken) { _ in preview = nil; error = nil }
                            }
                        }
                    }

                    if let error {
                        Card { Label(error, systemImage: "xmark.octagon.fill").font(.footnote).foregroundStyle(.red) }
                    }

                    if let preview {
                        SectionLabel("Preview")
                        Card {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 12) {
                                    AppIconView(name: preview.name, iconURL: preview.iconURL, size: 44)
                                    VStack(alignment: .leading) {
                                        Text(preview.name).font(.headline)
                                        Text(preview.apps.count.counted("app"))
                                            .font(.footnote).foregroundStyle(.secondary)
                                    }
                                }
                                ForEach(preview.apps.prefix(Self.previewLimit)) { app in
                                    previewRow(app)
                                }
                                if let warning = preview.warning {
                                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                                        .font(.footnote).foregroundStyle(Theme.warn)
                                }
                                if preview.apps.isEmpty, case .githubOwner = previewKind {
                                    Text(model.hasGitHubToken
                                         ? "No repository here has an .ipa in its releases yet. Missing a private one? Check that your token can read it."
                                         : "No public repository here has an .ipa in its releases yet. Private ones need a token (Settings › GitHub).")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                                if preview.apps.count > Self.previewLimit {
                                    Text("+ \(preview.apps.count - Self.previewLimit) more. Add the source to browse and search them all.")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                                Text("Get adds this source and installs the app straight away. Add only adds the source.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background(Theme.page.ignoresSafeArea())
            .navigationTitle("Add Source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if checking {
                        ProgressView()
                    } else if preview != nil {
                        Button(startedKeys.isEmpty ? "Add" : "Done") { add() }.fontWeight(.bold)
                    } else {
                        Button("Check") { Task { await check() } }.disabled(parsed == nil)
                    }
                }
            }
            .task { if parsed != nil { await check() } }
        }
    }

    @ViewBuilder
    private func previewRow(_ app: CatalogApp) -> some View {
        let key = startedKeys[app.id]
        let phase = key.flatMap { model.phase(for: $0) }
        let latest = app.latest(includeBetas: model.settings.includeBetaUpdates) ?? app.versions.first
        HStack(spacing: 10) {
            AppIconView(name: app.name, iconURL: app.iconURL, tintHex: app.tintHex, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                if let phase {
                    PhaseText(phase: phase) { if let key { model.dismissPhase(key) } }
                } else {
                    VersionText(latest: latest?.displayVersion ?? "No .ipa", isBeta: latest?.isPrerelease == true)
                }
            }
            Spacer()
            if latest != nil {
                ActionPill(title: "Get", phase: phase, action: { getNow(app) },
                           cancel: { if let key { model.cancel(key) } })
            }
        }
    }

    private func getNow(_ app: CatalogApp) {
        guard let kind = previewKind ?? parsed, let preview else { return }
        if let key = model.addSourceAndGet(kind, catalog: preview, appID: app.id) {
            startedKeys[app.id] = key
        }
    }

    private func check() async {
        guard let kind = parsed else { return }
        checking = true
        defer { checking = false }
        do {
            preview = try await model.fetchCatalog(kind)
            previewKind = kind
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func add() {
        guard let kind = previewKind ?? parsed else { return }
        model.addSource(kind, catalog: preview)
        Haptics.success()
        dismiss()
    }
}
