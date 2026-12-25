import SafariServices
import SwiftUI
import UniformTypeIdentifiers
import XSignCore

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ScreenHeader(title: "Settings")
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                }
                Section {
                    row("Certificates", icon: "checkmark.seal.fill", tint: model.activeCertificate?.expiryTint ?? .gray,
                        value: model.activeCertificate?.expiryText ?? "None") { CertificatesView() }
                    row("GitHub", icon: "chevron.left.forwardslash.chevron.right", tint: .black,
                        value: model.hasGitHubToken ? "Token set" : "No token") { GitHubSettingsView() }
                    row("Updates", icon: "arrow.down.circle.fill", tint: Theme.accent,
                        value: model.settings.includeBetaUpdates ? "Incl. betas" : "Stable") { UpdateSettingsView() }
                    row("Installer", icon: "lock.shield.fill", tint: model.installTrusted == true ? .blue : .orange,
                        value: model.installTrusted == true ? "Ready" : "Set up") { InstallerSettingsView() }
                    row("Homelab", icon: "server.rack", tint: .gray, value: "") { HomelabSettingsView() }
                }
                Section {
                    Picker("Appearance", selection: $model.settings.appearance) {
                        ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                    }
                    row("Licenses", icon: "doc.text.fill", tint: .gray, value: "") { LicensesView() }
                } footer: {
                    Text("XSign \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")")
                        .font(Theme.mono(.caption))
                }
            }
            .font(Theme.mono(.body))
            .screen()
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private func row<Destination: View>(_ title: String, icon: String, tint: Color, value: String,
                                        @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink {
            destination()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(title)
                Spacer()
                Text(value).font(Theme.mono(.caption)).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Certificates

struct CertificatesView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showingImport = false

    var body: some View {
        Form {
            Section {
                ForEach(model.certificates) { certificate in
                    Button { model.selectCertificate(certificate.id) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "checkmark.seal.fill").foregroundStyle(certificate.expiryTint).font(.title3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(certificate.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                Text([certificate.teamName, certificate.expiryText,
                                      certificate.deviceCount > 0 ? "\(certificate.deviceCount) devices" : nil]
                                    .compactMap { $0 }.joined(separator: " · "))
                                    .font(Theme.mono(.caption)).foregroundStyle(.secondary)
                                if let appID = certificate.applicationIdentifier {
                                    Text(appID).font(Theme.mono(.caption2)).foregroundStyle(.secondary)
                                }
                                if let profile = certificate.profile {
                                    Text("App Group: \(profile.hasAppGroup ? "Yes" : "No") · Shared keychain: \(profile.hasSharedKeychain ? "Yes" : "No")")
                                        .font(Theme.mono(.caption2)).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if model.activeCertificate?.id == certificate.id {
                                Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                            }
                        }
                    }
                }
                .onDelete { offsets in
                    offsets.map { model.certificates[$0].id }.forEach(model.deleteCertificate)
                }
                Button { showingImport = true } label: { Label("Import Certificate", systemImage: "plus.circle.fill") }
            } footer: {
                Text("A .p12 identity and a .mobileprovision that includes this iPhone. The checked one signs everything. Passwords stay inside XSign, where apps it signs can't read them. Widgets and app extensions need an App Group or a shared keychain.")
            }
        }
        .font(Theme.mono(.body))
        .screen()
        .navigationTitle("Certificates")
        .sheet(isPresented: $showingImport) { CertificateImportView() }
    }
}

// MARK: - GitHub

struct GitHubSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var token = Secrets.get(Secrets.githubTokenKey) ?? ""
    @State private var saved = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Paste the address of a GitHub owner or repository on the Repos tab and XSign reads the releases, so projects that publish an .ipa update like any other source.")
                            .font(Theme.mono(.subheadline))
                        Text("Pre-releases are included and marked as betas, so the update rules can leave them alone.")
                            .font(Theme.mono(.caption)).foregroundStyle(.secondary)
                    }
                }

                SectionLabel("Requests")
                Card {
                    if let rate = model.rateLimit {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("\(rate.remaining)").font(.system(size: 30, weight: .bold, design: .rounded))
                                Text("of \(rate.limit) left this hour").font(Theme.mono(.subheadline)).foregroundStyle(.secondary)
                            }
                            ProgressView(value: Double(rate.remaining), total: Double(max(rate.limit, 1)))
                                .tint(rate.remaining < rate.limit / 10 ? .orange : Theme.accent)
                            Text("Resets \(rate.resetAt.formatted(date: .omitted, time: .shortened)) · measured \(rate.measuredAt.relative)")
                                .font(Theme.mono(.caption)).foregroundStyle(.secondary)
                            if rate.isAnonymous {
                                Text("No token in use: GitHub allows 60 requests an hour and private repos can't be read.")
                                    .font(Theme.mono(.caption)).foregroundStyle(.orange)
                            }
                        }
                    } else {
                        Text("Nothing measured yet. Add a GitHub owner or repository as a source and this fills in from the reply.")
                            .font(Theme.mono(.subheadline)).foregroundStyle(.secondary)
                    }
                }

                SectionLabel("Token")
                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        SecureField("ghp_… or github_pat_…", text: $token)
                            .font(Theme.mono(.body))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(12)
                            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .onChange(of: token) { _ in saved = false }
                        HStack {
                            Button(saved ? "Saved" : "Save", action: save)
                                .font(Theme.mono(.body, weight: .semibold))
                                .disabled(token == (Secrets.get(Secrets.githubTokenKey) ?? ""))
                            Spacer()
                            if !token.isEmpty {
                                Button("Remove", role: .destructive) { token = ""; save() }
                                    .font(Theme.mono(.caption))
                            }
                        }
                        Text("Kept inside XSign, out of preferences and out of the keychain other apps can share.")
                            .font(Theme.mono(.caption)).foregroundStyle(.secondary)
                    }
                }

                SectionLabel("Making a token")
                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("On github.com open Settings › Developer settings › Personal access tokens › Fine-grained tokens › Generate new token. Under Repository access pick All repositories, so apps you publish later show up too, or only the private repos XSign should read. Under Permissions add Contents: Read-only. Public repos need no permissions at all. Copy the token it shows you once and paste it here.")
                            .font(Theme.mono(.subheadline))
                        Link(destination: URL(string: "https://github.com/settings/personal-access-tokens/new")!) {
                            Label("Open the token page", systemImage: "arrow.up.right.square")
                                .font(Theme.mono(.subheadline, weight: .semibold))
                        }
                    }
                }
            }
            .padding(16)
        }
        .screen()
        .navigationTitle("GitHub")
        .navigationBarTitleDisplayMode(.inline)
        .task { if model.rateLimit == nil || model.rateLimit!.measuredAt.timeIntervalSinceNow < -300 { await model.refreshRateLimit() } }
    }

    private func save() {
        Secrets.set(token.trimmingCharacters(in: .whitespacesAndNewlines), for: Secrets.githubTokenKey)
        saved = true
        Haptics.success()
        Task {
            await model.refreshRateLimit()
            await model.refreshAll()
        }
    }
}

// MARK: - Updates

struct UpdateSettingsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle("Include betas", isOn: $model.settings.includeBetaUpdates)
            } footer: {
                Text("Off: GitHub pre-releases and beta apps are listed but never offered as updates. On: the newest build wins, beta or not.")
            }
            Section {
                Button("Allow Update Notifications") { Task { await UpdateNotifier.requestAuthorization() } }
            } footer: {
                Text("XSign refreshes every source when opened and periodically in the background, and notifies you with a one-tap Update action.")
            }
        }
        .font(Theme.mono(.body))
        .screen()
        .navigationTitle("Updates")
    }
}

// MARK: - Installer

struct InstallerSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var busy = false
    @State private var message: String?
    @State private var safari: SafariLink?
    @State private var confirmNew = false

    var body: some View {
        Form {
            Section {
                HStack {
                    Text("Status")
                    Spacer()
                    Text(statusText).font(Theme.mono(.caption, weight: .semibold)).foregroundStyle(statusTint)
                }
                if let pack = model.sslPack {
                    HStack {
                        Text("Certificate")
                        Spacer()
                        Text(pack.rootName).font(Theme.mono(.caption)).foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Valid until")
                        Spacer()
                        Text(pack.expiresAt.formatted(date: .abbreviated, time: .omitted))
                            .font(Theme.mono(.caption)).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("iOS only installs apps from HTTPS addresses it trusts. XSign makes its own certificate on this iPhone for the local addresses localhost and local.backloop.dev, and iOS needs to be told once to trust it.")
            }

            if model.installTrusted != true {
                Section {
                    step(1, "Tap Download Profile below, then Allow.")
                    step(2, "Open the Settings app › General › VPN & Device Management › \(model.sslPack?.rootName ?? "XSign Local Install") › Install.")
                    step(3, "Settings › General › About › Certificate Trust Settings › turn on \(model.sslPack?.rootName ?? "XSign Local Install").")
                    step(4, "Come back to XSign. Status shows Trusted.")
                    Button {
                        Task {
                            busy = true
                            defer { busy = false }
                            do { safari = SafariLink(url: try await model.startTrustProfileServer()) } catch { message = error.localizedDescription }
                        }
                    } label: {
                        HStack {
                            Label("Download Profile", systemImage: "arrow.down.doc")
                            Spacer()
                            if busy { ProgressView() }
                        }
                    }
                } header: {
                    SectionLabel("Trust the certificate once")
                }
            }

            Section {
                Button("Check Again") { Task { await model.refreshInstallTrust() } }
                Button("Make New Certificate", role: .destructive) { confirmNew = true }
                if let message { Text(message).font(Theme.mono(.caption)).foregroundStyle(.secondary) }
            } footer: {
                Text("A new certificate has to be trusted again. Remove the old profile in VPN & Device Management afterwards.")
            }
            Section {
                Button("Clear Temporary Files") { AppPaths.clearWork() }
            }
        }
        .font(Theme.mono(.body))
        .screen()
        .navigationTitle("Installer")
        .task {
            if model.sslPack == nil { _ = try? await model.ensureSSLPack() }
            await model.refreshInstallTrust()
        }
        .sheet(item: $safari) { link in
            SafariView(url: link.url).ignoresSafeArea()
        }
        .confirmationDialog("Make a new install certificate?", isPresented: $confirmNew, titleVisibility: .visible) {
            Button("Make New Certificate", role: .destructive) {
                Task {
                    do {
                        let pack = try await model.newSSLPack()
                        message = "Made \(pack.rootName). Trust it with the steps above."
                    } catch {
                        message = error.localizedDescription
                    }
                }
            }
        }
    }

    private var statusText: String {
        switch model.installTrusted {
        case .some(true): return "Trusted"
        case .some(false): return "Not trusted yet"
        case .none: return "Checking…"
        }
    }

    private var statusTint: Color { model.installTrusted == true ? .green : .orange }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)").font(Theme.mono(.caption, weight: .bold)).foregroundStyle(Theme.accent)
            Text(text).font(Theme.mono(.caption))
        }
    }
}

struct SafariLink: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

/// Safari inside XSign: it can hand a configuration profile to iOS, and XSign
/// stays open meanwhile so its local server keeps answering.
struct SafariView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

// MARK: - Homelab

struct HomelabSettingsView: View {
    @State private var feedToken = Secrets.get(Secrets.feedTokenKey) ?? ""

    var body: some View {
        Form {
            Section {
                SecureField("Feed token (optional)", text: $feedToken)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Save") {
                    Secrets.set(feedToken.trimmingCharacters(in: .whitespacesAndNewlines), for: Secrets.feedTokenKey)
                    Haptics.success()
                }
            } footer: {
                Text("Any source URL on your network works on the Repos tab, e.g. https://nas.local/apps/source.json in AltStore or XSign feed format. This token is sent as a Bearer header to sources set to use it.")
            }
        }
        .font(Theme.mono(.body))
        .screen()
        .navigationTitle("Homelab")
    }
}

/// Import a .p12 + .mobileprovision pair.
struct CertificateImportView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    private struct PickedFile {
        let name: String
        let data: Data
    }

    @State private var p12: PickedFile?
    @State private var profile: PickedFile?
    @State private var password = ""
    @State private var showPicker = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    fileRow(title: "Certificate (.p12)", file: p12)
                    fileRow(title: "Provisioning Profile", file: profile)
                    SecureField("Certificate password", text: $password)
                        .textContentType(.password)
                } footer: {
                    Text("Tap each row and pick the file. A single tap on a file picks it. XSign tells the .p12 and the profile apart by themselves. Export the .p12 from Keychain Access (or your signing service), and get the profile from the Apple Developer portal.")
                }
                if let error {
                    Section { Label(error, systemImage: "xmark.octagon.fill").foregroundStyle(.red) }
                }
            }
            .navigationTitle("Import Certificate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import", action: importFiles).disabled(p12 == nil || profile == nil)
                }
            }
            .documentPicker(isPresented: $showPicker, contentTypes: [.pkcs12, .mobileProvision, .data],
                            onPick: handlePicked)
        }
    }

    private func fileRow(title: String, file: PickedFile?) -> some View {
        Button { error = nil; showPicker = true } label: {
            HStack {
                Image(systemName: file == nil ? "doc.badge.plus" : "checkmark.circle.fill")
                    .foregroundStyle(file == nil ? Theme.accent : Color.green)
                Text(title).foregroundStyle(.primary)
                Spacer()
                Text(file?.name ?? "Choose…")
                    .font(Theme.mono(.caption))
                    .foregroundStyle(file == nil ? Theme.accent : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private func handlePicked(_ urls: [URL]) {
        var unknown: [String] = []
        for url in urls {
            defer { try? FileManager.default.removeItem(at: url) } // our private copy
            guard let data = try? Data(contentsOf: url) else {
                unknown.append(url.lastPathComponent)
                continue
            }
            let file = PickedFile(name: url.lastPathComponent, data: data)
            switch url.pathExtension.lowercased() {
            case "p12", "pfx":
                p12 = file
            case "mobileprovision", "provisionprofile":
                profile = file
            default:
                // No telling extension: a profile contains a plist, a .p12 doesn't.
                if (try? ProvisioningProfile.parse(data)) != nil { profile = file } else { p12 = file }
            }
        }
        error = unknown.isEmpty ? nil : "Couldn't read \(unknown.joined(separator: ", "))."
    }

    private func importFiles() {
        guard let p12, let profile else { return }
        do {
            try model.importCertificate(p12Data: p12.data, profileData: profile.data, password: password)
            Haptics.success()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Licenses

/// The licenses of the open-source packages in the app, from the same file as
/// in the repository.
struct LicensesView: View {
    private static let notices: [LicenseNotice] = {
        guard let url = Bundle.main.url(forResource: "THIRD-PARTY-NOTICES", withExtension: "md"),
              let markdown = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return LicenseNotice.parse(markdown)
    }()

    var body: some View {
        Form {
            Section {
                ForEach(Self.notices) { notice in
                    NavigationLink(notice.name) { LicenseTextView(notice: notice) }
                }
            } footer: {
                Text("XSign includes these open-source packages. Their licenses ask that these notices come with the app.")
            }
        }
        .font(Theme.mono(.body))
        .screen()
        .navigationTitle("Licenses")
    }
}

struct LicenseTextView: View {
    let notice: LicenseNotice

    var body: some View {
        ScrollView {
            // Some run to hundreds of paragraphs, so only what's on screen is laid out.
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(notice.paragraphs.indices, id: \.self) { index in
                    Text(verbatim: notice.paragraphs[index])
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(16)
        }
        .screen()
        .navigationTitle(notice.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
