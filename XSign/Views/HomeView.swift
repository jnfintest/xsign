import SwiftUI
import XSignCore

/// Overview of what you have: pending updates, signing status and your own
/// apps. Browsing what sources offer happens on the Apps and Repos tabs, so
/// a source with thousands of apps doesn't flood this screen.
struct HomeView: View {
    @EnvironmentObject private var model: AppModel

    private static let yourAppsLimit = 8

    private var needsSetup: Bool {
        model.sources.isEmpty || model.activeCertificate == nil || model.installTrusted == false
    }

    private static func lastUsed(_ item: LibraryItem) -> Date {
        item.installed?.installedAt ?? item.signedAt ?? item.addedAt
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ScreenHeader(title: "Home",
                                 detail: Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide))) {
                        RefreshButton()
                    }
                    if needsSetup { setupCard }
                    let updates = model.pendingUpdates
                    updatesCard(updates)
                    if !needsSetup, let certificate = model.activeCertificate { certificateCard(certificate) }
                    stats
                    yourAppsSection(updates)
                }
                .padding(.horizontal, 16)
            }
            .refreshable { await model.pullToRefresh() }
            .screen()
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: CatalogEntry.self) { CatalogAppDetailView(entryKey: $0.key) }
        }
    }

    // MARK: Setup

    private var setupCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                Text("Get set up").font(.title3.bold())
                step(done: !model.sources.isEmpty, title: "Add a source",
                     detail: "A GitHub owner, repo or source URL, on the Repos tab.") { model.selectedTab = .repos }
                step(done: model.activeCertificate != nil, title: "Import a certificate",
                     detail: ".p12 + .mobileprovision, in Settings.") { model.selectedTab = .settings }
                step(done: model.hasGitHubToken, title: "Add a GitHub token (private repos)",
                     detail: "Settings › GitHub.") { model.selectedTab = .settings }
                step(done: model.installTrusted == true, title: "Trust the install certificate",
                     detail: "Once, in Settings › Installer.") { model.selectedTab = .settings }
            }
        }
    }

    private func step(done: Bool, title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(done ? Theme.good : Theme.accentText)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.body.weight(.medium)).foregroundStyle(.primary)
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                if !done { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(done)
    }

    // MARK: Updates

    @ViewBuilder
    private func updatesCard(_ updates: [PendingUpdate]) -> some View {
        if updates.isEmpty {
            Card {
                HStack(spacing: 12) {
                    let hasSourceApps = model.library.contains { $0.catalogKey != nil }
                    Image(systemName: hasSourceApps ? "checkmark.circle.fill" : "arrow.down.circle")
                        .font(.title3)
                        .foregroundStyle(hasSourceApps ? Theme.good : Color.secondary)
                    Text(hasSourceApps ? "Everything is up to date" : "Apps you get from a source show their updates here.")
                        .font(hasSourceApps ? .body.weight(.medium) : .subheadline)
                        .foregroundStyle(hasSourceApps ? Color.primary : Color.secondary)
                }
            }
        } else {
            VStack(spacing: 0) {
                HStack {
                    Text(updates.count.counted("update"))
                        .font(.system(.title2, design: .rounded).weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if updates.count > 1 {
                        ActionPill(title: "Update All", kind: .solid) { model.updateAll() }
                    }
                }
                .frame(minHeight: 44)
                .padding(.leading, 18)
                .padding(.trailing, 14)
                .padding(.vertical, 10)
                ForEach(updates) { update in
                    ListRow(isFirst: false, inset: 68) { UpdateRow(update: update) }
                }
            }
            .padding(.bottom, 4)
            .cardSurface()
        }
    }

    // MARK: Certificate

    private func certificateCard(_ certificate: CertificateRecord) -> some View {
        Button { model.selectedTab = .settings } label: {
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.seal.fill").font(.title3).foregroundStyle(certificate.expiryTint)
                    Text(certificate.teamName ?? certificate.name).font(.body.weight(.medium)).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(certificate.expiryText)
                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                        .foregroundStyle(certificate.expiryTint)
                        .lineLimit(1)
                        .fixedSize()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                if let months = certificate.monthsLeft {
                    HStack(spacing: 4) {
                        ForEach(0..<12, id: \.self) { month in
                            Capsule()
                                .fill(month < months ? certificate.expiryTint : Color(.tertiarySystemFill))
                                .frame(height: 6)
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
            .padding(14)
            .cardSurface()
        }
        .buttonStyle(PressStyle())
        .accessibilityHint("Opens Settings, where you can change it")
    }

    // MARK: Numbers

    private var stats: some View {
        HStack(spacing: 0) {
            stat(model.sources.count, "sources") { model.selectedTab = .repos }
            Divider().frame(height: 36)
            stat(model.library.filter { $0.installed != nil }.count, "installed") { model.selectedTab = .library }
            Divider().frame(height: 36)
            stat(model.library.filter(\.hasSignedCopy).count, "signed") { model.selectedTab = .library }
        }
        .cardSurface()
    }

    private func stat(_ value: Int, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Text(value.formatted()).font(.system(.title2, design: .rounded).weight(.bold))
                Text(label).font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }

    // MARK: Your apps

    /// Apps you have through XSign, most recently installed first. The ones
    /// waiting for an update are already listed above.
    @ViewBuilder
    private func yourAppsSection(_ updates: [PendingUpdate]) -> some View {
        let waiting = Set(updates.map(\.id))
        let apps = model.library.filter { !waiting.contains($0.id) }
            .sorted { Self.lastUsed($0) > Self.lastUsed($1) }
        if model.library.isEmpty {
            SectionLabel("Your apps")
            Card {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Apps you get show up here, so you can see what you have and what needs updating.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    ActionPill(title: "Browse Apps") { model.selectedTab = .apps }
                }
            }
        } else if !apps.isEmpty {
            SectionLabel("Your apps", trailing: apps.count > Self.yourAppsLimit
                         ? AnyView(Button("See All") { model.selectedTab = .library }
                             .font(.subheadline.weight(.medium)).foregroundStyle(Theme.accentText))
                         : nil)
            RowList(items: Array(apps.prefix(Self.yourAppsLimit)), inset: 68) { YourAppRow(item: $0) }
        }
    }
}

struct UpdateRow: View {
    @EnvironmentObject private var model: AppModel
    let update: PendingUpdate

    var body: some View {
        let phase = model.phase(for: update.entry.key)
        NavigationLink(value: update.entry) {
            HStack(spacing: 12) {
                AppIconView(name: update.item.name, iconFileName: update.item.iconFileName,
                            iconURL: update.entry.app.iconURL, tintHex: update.entry.app.tintHex, size: 42)
                VStack(alignment: .leading, spacing: 1) {
                    Text(update.item.name).font(.body.weight(.medium)).lineLimit(1)
                    if let phase {
                        PhaseText(phase: phase) { model.dismissPhase(update.entry.key) }
                    } else {
                        VersionText(installed: update.item.installed?.displayVersion ?? "?",
                                    latest: update.release.displayVersion,
                                    isBeta: update.release.isPrerelease, highlighted: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ActionPill(title: "Update", phase: phase,
                           action: { model.update(update) }, cancel: { model.cancel(update.entry.key) })
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Compact row for one of your apps: what's installed and whether it's current.
struct YourAppRow: View {
    @EnvironmentObject private var model: AppModel
    let item: LibraryItem

    var body: some View {
        let entry = item.catalogKey.flatMap(model.entry(forKey:))
        if let entry {
            NavigationLink(value: entry) { content(entry) }.buttonStyle(.plain)
        } else {
            Button { model.selectedTab = .library } label: { content(nil) }.buttonStyle(.plain)
        }
    }

    private func content(_ entry: CatalogEntry?) -> some View {
        let phase = model.phase(for: item.jobKey)
        return HStack(spacing: 12) {
            AppIconView(name: item.name, iconFileName: item.iconFileName, iconURL: entry?.app.iconURL,
                        tintHex: entry?.app.tintHex, size: 42)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).font(.body.weight(.medium)).lineLimit(1)
                if let phase {
                    PhaseText(phase: phase) { model.dismissPhase(item.jobKey) }
                } else {
                    Text(subtitle(entry)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            status(entry)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }

    private func subtitle(_ entry: CatalogEntry?) -> String {
        let version = item.installed?.displayVersion ?? item.displayVersion
        guard let source = entry?.source.name ?? item.sourceName else { return "\(version) · imported" }
        return "\(version) · \(source)"
    }

    @ViewBuilder
    private func status(_ entry: CatalogEntry?) -> some View {
        if item.installed == nil {
            Chip(text: "not installed", tint: .secondary)
        } else if item.catalogKey != nil && entry == nil && model.catalogsLoaded {
            Chip(text: "no source", tint: Theme.warn)
        } else {
            Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Theme.good)
                .accessibilityLabel("Up to date")
        }
    }
}
