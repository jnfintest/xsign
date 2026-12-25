import SwiftUI
import UniformTypeIdentifiers
import XSignCore

extension UTType {
    static let ipa = UTType(importedAs: "com.apple.itunes.ipa", conformingTo: .data)
    static let mobileProvision = UTType(importedAs: "com.apple.mobileprovision", conformingTo: .data)
}

/// Apps XSign holds: signed copies ready to install, re-sign or share,
/// plus IPAs imported from Files.
struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var importing = false
    @State private var importError: String?
    @State private var busyImporting = false
    @State private var showingURLImport = false

    private var signed: [LibraryItem] { model.library.filter(\.hasSignedCopy) }
    private var unsigned: [LibraryItem] { model.library.filter { !$0.hasSignedCopy } }

    private var headerDetail: String {
        guard let certificate = model.activeCertificate else { return "No certificate yet" }
        return "Signing with \(certificate.teamName ?? certificate.name)"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ScreenHeader(title: "Library", detail: headerDetail) {
                        if busyImporting {
                            ProgressView().frame(width: 44, height: 44)
                        } else {
                            Menu {
                                Button { model.selectedTab = .repos } label: {
                                    Label("From a Repo or Source", systemImage: "folder.badge.plus")
                                }
                                Button { importing = true } label: { Label("Import from Files", systemImage: "doc") }
                                Button { showingURLImport = true } label: { Label("Download from URL", systemImage: "link") }
                            } label: {
                                CircleIcon(systemImage: "plus", prominent: true)
                            }
                            .accessibilityLabel("Add an app")
                        }
                    }

                    if model.library.isEmpty {
                        Card {
                            VStack(alignment: .leading, spacing: 10) {
                                Image(systemName: "shippingbox").font(.largeTitle).foregroundStyle(Theme.accentText)
                                Text("Library is empty").font(.title3.bold())
                                Text("Apps you get from a repo or source land here, signed and ready to reinstall or share. You can also add an .ipa from Files or a direct link with +.")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if !signed.isEmpty {
                        SectionLabel("Signed")
                        RowList(items: signed, inset: 72) { LibraryRow(item: $0) }
                    }
                    if !unsigned.isEmpty {
                        SectionLabel("Not signed yet")
                        RowList(items: unsigned, inset: 72) { LibraryRow(item: $0) }
                    }
                }
                .padding(.horizontal, 16)
                // .data as well: some iOS versions don't map .ipa to a type, which
                // would grey the file out. Non-IPAs are rejected on import.
                .documentPicker(isPresented: $importing, contentTypes: [.ipa, .zip, .data]) { urls in
                    Task {
                        busyImporting = true
                        defer { busyImporting = false }
                        for url in urls {
                            do { try await model.importIPA(from: url) } catch { importError = error.localizedDescription }
                            try? FileManager.default.removeItem(at: url) // our private copy
                        }
                    }
                }
            }
            .screen()
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showingURLImport) { URLImportView() }
            .alert("Import failed", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(importError ?? "")
            }
        }
    }
}

/// An app XSign holds: the button does what the app needs next, and the menu
/// has the rest.
struct LibraryRow: View {
    @EnvironmentObject private var model: AppModel
    let item: LibraryItem
    @State private var confirmDelete = false

    var body: some View {
        let phase = model.phase(for: item.jobKey)
        let entry = item.catalogKey.flatMap(model.entry(forKey:))
        let hasUpdate = entry.map(model.hasUpdate) ?? false
        HStack(spacing: 12) {
            AppIconView(name: item.name, iconFileName: item.iconFileName, iconURL: entry?.app.iconURL,
                        tintHex: entry?.app.tintHex, size: 46)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).font(.body.weight(.medium)).lineLimit(1)
                if let phase {
                    PhaseText(phase: phase) { model.dismissPhase(item.jobKey) }
                } else {
                    Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    Text(item.signedBundleIdentifier ?? item.bundleIdentifier)
                        .font(.footnote).foregroundStyle(Theme.beta)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 0) {
                if hasUpdate, let entry {
                    ActionPill(title: "Update", phase: phase,
                               action: { model.get(entry) }, cancel: { model.cancel(item.jobKey) })
                } else {
                    ActionPill(title: item.installed == nil ? "Install" : "Reinstall",
                               kind: item.installed == nil ? .tinted : .quiet, phase: phase,
                               action: { model.install(item.id) }, cancel: { model.cancel(item.jobKey) })
                }
                if phase?.isBusy != true {
                    Menu {
                        actions(hasUpdate: hasUpdate)
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.primary)
                            .frame(width: 34, height: 34)
                            .background(Theme.raised, in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("More for \(item.name)")
                }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 9)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .contextMenu { actions(hasUpdate: hasUpdate) }
        .confirmationDialog("Delete \(item.name) from XSign?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { model.deleteLibraryItem(item.id) }
        } message: {
            Text("Removes XSign's copies of the IPA. The app on your Home Screen is not touched.")
        }
    }

    /// The version, plus who signed it if that isn't the certificate named at
    /// the top of the screen, or where it came from if it isn't signed yet.
    private var detail: String {
        guard item.hasSignedCopy, let signer = item.signedCertificateName else {
            return "\(item.displayVersion) · \(item.sourceName ?? "imported")"
        }
        if item.signedCertificateID == model.activeCertificate?.id { return item.displayVersion }
        // "iPhone Distribution: Name" → "Name"
        return "\(item.displayVersion) · \(signer.components(separatedBy: ": ").last ?? signer)"
    }

    @ViewBuilder
    private func actions(hasUpdate: Bool) -> some View {
        Button { model.install(item.id) } label: {
            // With an update waiting, the row's button gets the new version instead.
            Label(hasUpdate ? "Install \(item.displayVersion) Again" : "Install", systemImage: "arrow.down.app")
        }
        Button { model.resign(item.id) } label: { Label("Re-sign & Install", systemImage: "arrow.triangle.2.circlepath") }
        if let url = model.shareURL(for: item) {
            ShareLink(item: url) { Label("Share IPA", systemImage: "square.and.arrow.up") }
        }
        Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
    }
}

/// Download an .ipa from a direct link into the Library.
struct URLImportView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var progress: Double?
    @State private var error: String?

    private var url: URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else { return nil }
        return url
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://…/App.ipa", text: $input, axis: .vertical)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    PasteButton(payloadType: String.self) { strings in
                        if let first = strings.first { input = first }
                    }
                } footer: {
                    Text("For a one-off .ipa link. To keep an app updated, add its GitHub repo or source on the Repos tab instead.")
                }
                if let progress {
                    Section {
                        ProgressView(value: progress) { Text("Downloading \(Int(progress * 100))%").font(.footnote) }
                    }
                }
                if let error {
                    Section { Label(error, systemImage: "xmark.octagon.fill").foregroundStyle(.red) }
                }
            }
            .navigationTitle("Download IPA")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Download") { Task { await download() } }
                        .disabled(url == nil || progress != nil)
                }
            }
        }
    }

    private func download() async {
        guard let url else { return }
        error = nil
        progress = 0
        do {
            try await model.importIPA(fromRemote: url) { progress = $0 }
            Haptics.success()
            dismiss()
        } catch {
            self.error = error.localizedDescription
            progress = nil
        }
    }
}
