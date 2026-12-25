import SwiftUI
import XSignCore

/// Browse what your sources offer. It doesn't list every app at once: each
/// source shows its newest few, picking a source at the top lists all of its
/// apps, and search covers everything, a page at a time.
struct AppsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var search = ""
    @State private var pickedSource: UUID?

    private static let previewCount = 4

    private var query: String { search.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ScreenHeader(title: "Apps",
                                 detail: model.sources.isEmpty ? nil : "From \(model.sources.count.counted("source"))")
                    SearchField(prompt: "Search \(searchCount.counted("app"))", text: $search)
                    if model.sources.count > 1 { sourcePicker }
                    content
                }
                .padding(.horizontal, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await model.pullToRefresh() }
            .screen()
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: CatalogEntry.self) { CatalogAppDetailView(entryKey: $0.key) }
            .navigationDestination(for: UUID.self) { SourceDetailView(sourceID: $0) }
        }
    }

    /// The source picked at the top, unless it was removed meanwhile.
    private var picked: SourceRecord? {
        model.sources.first { $0.id == pickedSource }
    }

    private var searchCount: Int {
        guard let picked else { return model.index.count }
        return model.index.count(in: picked.id)
    }

    private var sourcePicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                sourceChip("All apps", id: nil)
                ForEach(model.sources) { sourceChip($0.name, id: $0.id) }
            }
            .padding(.horizontal, 16)
        }
        .padding(.horizontal, -16)
        .padding(.vertical, -6)
    }

    private func sourceChip(_ title: String, id: UUID?) -> some View {
        let isPicked = picked?.id == id
        return Button {
            Haptics.tap()
            pickedSource = id
        } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .foregroundStyle(isPicked ? Theme.accentText : Color.primary)
                .background(isPicked ? Theme.accentTint : Theme.card, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }

    @ViewBuilder
    private var content: some View {
        if model.sources.isEmpty {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Nothing here yet").font(.headline)
                    Text("Apps come from your sources. Add a GitHub owner, a repo or a source URL on the Repos tab.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    ActionPill(title: "Open Repos") { model.selectedTab = .repos }
                }
            }
        } else if !model.catalogsLoaded {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 24)
        } else if !query.isEmpty || picked != nil {
            CatalogResultsList(query: query, sourceID: picked?.id)
        } else {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(model.sources) { source in
                    sourceSection(source)
                }
            }
        }
    }

    @ViewBuilder
    private func sourceSection(_ source: SourceRecord) -> some View {
        NavigationLink(value: source.id) {
            SectionLabel(source.name, trailing: AnyView(
                HStack(spacing: 4) {
                    Text(model.index.count(in: source.id).counted("app"))
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.accentText)
                .fixedSize()
            ))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        let newest = model.index.newest(in: source.id, limit: Self.previewCount)
        if newest.isEmpty {
            Card {
                Text(model.refreshingSources.contains(source.id) ? "Loading…" : (source.lastError ?? "No installable apps."))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        } else {
            RowList(items: newest, inset: 72) { entry in
                NavigationLink(value: entry) { CatalogRow(entry: entry) }.buttonStyle(.plain)
            }
        }
    }
}

/// Search box used on the Apps tab and source pages.
struct SearchField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .background(Theme.card, in: Capsule())
    }
}

/// Apps matching a query (in one source or all), a page at a time. Matching
/// runs off the main thread, so typing stays smooth with huge sources. Goes
/// inside a ScrollView.
struct CatalogResultsList: View {
    @EnvironmentObject private var model: AppModel
    let query: String
    let sourceID: UUID?

    /// Matches are positions in the index they were computed against, which
    /// is kept with them: after a refresh the old list stays on screen until
    /// the new one is ready, instead of collapsing.
    @State private var results: (index: CatalogIndex, matches: [Int], query: Query)?
    @State private var limit = Self.pageSize

    static let pageSize = 50

    private struct Query: Hashable, Sendable {
        let text: String
        let sourceID: UUID?
    }

    private struct SearchKey: Hashable {
        let query: Query
        let indexID: UUID
    }

    var body: some View {
        let current = Query(text: query, sourceID: sourceID)
        let index = model.index
        VStack(alignment: .leading, spacing: 12) {
            if let results {
                let matches = results.matches
                if matches.isEmpty {
                    Text(query.isEmpty ? "No installable apps found yet." : "No matches.")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .padding(.top, 8)
                        .padding(.horizontal, 4)
                } else {
                    SectionLabel(query.isEmpty
                                 ? matches.count.counted("app")
                                 : "\(matches.count.formatted()) match\(matches.count == 1 ? "" : "es")")
                    let entries = results.index.entries(at: matches.prefix(limit))
                    LazyVStack(spacing: 0) {
                        ForEach(entries) { entry in
                            ListRow(isFirst: entry.id == entries.first?.id, inset: 72) {
                                NavigationLink(value: entry) { CatalogRow(entry: entry, showsSource: sourceID == nil) }
                                    .buttonStyle(.plain)
                            }
                        }
                        if matches.count > limit {
                            // Reaching the end of the page loads the next one.
                            ProgressView()
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .onAppear { limit += Self.pageSize }
                        }
                    }
                    .padding(.vertical, 4)
                    .cardSurface()
                }
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 16)
            }
        }
        .task(id: SearchKey(query: current, indexID: index.id)) {
            let queryChanged = results?.query != current
            // Wait for typing to pause before searching.
            if queryChanged && results != nil && !current.text.isEmpty {
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled else { return }
            }
            let found = await Task.detached(priority: .userInitiated) {
                index.search(current.text, in: current.sourceID)
            }.value
            guard !Task.isCancelled else { return }
            if queryChanged { limit = Self.pageSize }
            results = (index, found, current)
        }
    }
}

/// An app with Get, Update or Reinstall.
struct CatalogRow: View {
    @EnvironmentObject private var model: AppModel
    let entry: CatalogEntry
    /// Off where the list is already about one source.
    var showsSource = false

    var body: some View {
        let item = model.libraryItem(for: entry)
        let phase = model.phase(for: entry.key)
        let latest = model.latestRelease(for: entry)
        let hasUpdate = model.hasUpdate(entry)
        HStack(spacing: 12) {
            AppIconView(name: entry.app.name, iconFileName: item?.iconFileName, iconURL: entry.app.iconURL,
                        tintHex: entry.app.tintHex, size: 46)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.app.name).font(.body.weight(.medium)).lineLimit(1)
                if let phase {
                    PhaseText(phase: phase) { model.dismissPhase(entry.key) }
                } else {
                    VersionText(installed: hasUpdate ? item?.installed?.displayVersion : nil,
                                latest: latest?.displayVersion ?? "No .ipa", isBeta: latest?.isPrerelease == true)
                    if showsSource {
                        Text(entry.source.name).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if latest != nil {
                ActionPill(title: item?.installed == nil ? "Get" : (hasUpdate ? "Update" : "Reinstall"),
                           kind: item?.installed == nil || hasUpdate ? .tinted : .quiet, phase: phase,
                           action: { model.get(entry) }, cancel: { model.cancel(entry.key) })
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }
}

/// Store-style page for one app: what's new, versions, information.
struct CatalogAppDetailView: View {
    @EnvironmentObject private var model: AppModel
    let entryKey: String

    var body: some View {
        ScrollView {
            if let entry = model.entry(forKey: entryKey) {
                content(entry).padding(16)
            } else if !model.catalogsLoaded {
                ProgressView().padding(32)
            } else {
                Text("This app is no longer offered by its source.")
                    .font(.subheadline).foregroundStyle(.secondary).padding(32)
            }
        }
        .screen()
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func content(_ entry: CatalogEntry) -> some View {
        let item = model.libraryItem(for: entry)
        let phase = model.phase(for: entry.key)
        let latest = model.latestRelease(for: entry)
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 16) {
                AppIconView(name: entry.app.name, iconFileName: item?.iconFileName, iconURL: entry.app.iconURL,
                            tintHex: entry.app.tintHex, size: 104)
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.app.name).font(.title2.bold())
                    Text(entry.app.developer ?? entry.source.name)
                        .font(.subheadline).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    if latest != nil {
                        ActionPill(title: item?.installed == nil ? "Get" : (model.hasUpdate(entry) ? "Update" : "Reinstall"),
                                   kind: .solid, phase: phase, action: { model.get(entry) }, cancel: { model.cancel(entry.key) })
                    }
                }
            }

            if let phase { StatusBanner(phase: phase) { model.dismissPhase(entry.key) } }

            HStack(spacing: 0) {
                stat("Installed", item?.installed?.displayVersion ?? "—")
                Divider().frame(height: 32)
                stat("Latest", latest?.displayVersion ?? "—")
                Divider().frame(height: 32)
                stat("Size", latest?.asset.size?.byteString ?? "—")
            }
            .padding(.vertical, 12)
            .cardSurface()

            if let summary = entry.app.subtitle ?? entry.app.summary, !summary.isEmpty {
                Text(summary).font(.subheadline)
            }

            if let latest {
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel("What's new")
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(latest.displayVersion).font(.subheadline.weight(.semibold))
                                if latest.isPrerelease { BetaTag() }
                                Spacer()
                                if let date = latest.publishedAt {
                                    Text(date.relative).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                            if let notes = latest.notes, !notes.isEmpty {
                                Text(markdown(notes)).font(.subheadline)
                            } else if let title = latest.title {
                                Text(title).font(.subheadline)
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                SectionLabel("Versions")
                RowList(items: Array(entry.app.versions.prefix(15)), inset: 14) { release in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(release.displayVersion).font(.subheadline.weight(.semibold))
                                if release.isPrerelease { BetaTag() }
                                if release.id == item?.installed?.releaseID { Chip(text: "installed", tint: Theme.good) }
                            }
                            if let date = release.publishedAt {
                                Text(date.formatted(date: .abbreviated, time: .omitted))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Menu {
                            Button { model.get(entry, release: release) } label: {
                                Label("Sign & Install This Version", systemImage: "arrow.down.circle")
                            }
                            Button { model.markInstalled(entry, release: release) } label: {
                                Label("Mark as Installed", systemImage: "checkmark.circle")
                            }
                            if let page = release.pageURL {
                                Link(destination: page) { Label("Open Release Page", systemImage: "safari") }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle").font(.title3).foregroundStyle(Theme.accentText)
                        }
                        .disabled(phase?.isBusy == true)
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 14)
                }
                Text("Installed some other way? Use Mark as Installed on that version so XSign knows what's on the phone.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                SectionLabel("Information")
                VStack(spacing: 0) {
                    infoRow("Source", entry.source.name)
                    infoRow("Address", entry.source.kind.address(of: entry.app))
                    let signed = item?.signedCertificateName
                    infoRow("Bundle ID", item?.bundleIdentifier.nilIfEmpty ?? entry.app.bundleIdentifier ?? "Read on first download",
                            isLast: signed == nil)
                    if let signed { infoRow("Signed with", signed, isLast: true) }
                }
                .cardSurface()
            }
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.footnote).foregroundStyle(.secondary)
            Text(value).font(.system(.body, design: .rounded).weight(.bold)).lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity)
    }

    private func infoRow(_ title: String, _ value: String, isLast: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).foregroundStyle(.secondary)
                Spacer(minLength: 16)
                Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
            }
            .font(.subheadline)
            .padding(.vertical, 11)
            .padding(.horizontal, 14)
            if !isLast { Divider().padding(.leading, 14) }
        }
    }

    private func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

/// Progress / result banner on detail pages.
struct StatusBanner: View {
    let phase: JobPhase
    var dismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            switch phase {
            case .finished:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.good).font(.title2)
            case .failed:
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red).font(.title2)
            default:
                ProgressRing(progress: phase.progress).frame(width: 24, height: 24)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(phase.label).font(.subheadline.weight(.semibold))
                if phase == .waitingForPrompt {
                    Text("Tap Install on the iOS prompt. The app lands on your Home Screen.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if !phase.isBusy {
                Button(action: dismiss) { Image(systemName: "xmark").font(.caption.weight(.bold)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .cardSurface()
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
