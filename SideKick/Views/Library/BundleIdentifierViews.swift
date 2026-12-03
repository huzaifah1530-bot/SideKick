import SwiftUI
import UniformTypeIdentifiers

/// A bundle ID box. Empty keeps the default ID.
struct BundleIdentifierSection: View {
    @Binding var text: String
    let defaultIdentifier: String

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isInvalid: Bool { !trimmed.isEmpty && BundleIdentifierInput.validated(trimmed) == nil }

    var body: some View {
        Section {
            TextField(defaultIdentifier, text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .foregroundStyle(isInvalid ? Color.red : Color.primary)
            let certificateIDs = BundleIdentifierInput.certificateAppIDs
            if !certificateIDs.isEmpty {
                Menu {
                    ForEach(certificateIDs) { item in
                        SwiftUI.Button("\(item.appID) (\(item.name))") { text = item.appID }
                    }
                } label: {
                    Label("Use a Certificate’s App ID", systemImage: "checkmark.seal")
                }
            }
        } header: {
            Text("Bundle ID")
        } footer: {
            if isInvalid {
                Text("Use letters, numbers, hyphens and dots, like com.example.app.").foregroundStyle(.red)
            } else {
                Text("Leave empty to keep the default.")
            }
        }
    }
}

/// Details → Change Bundle ID. iOS can't rename an installed app, so this installs it
/// again under the new ID. The current copy and its data stay until you delete it.
struct ChangeBundleIdentifierView: View {
    let app: InstalledAppSummary
    let accountStore: SigningAccountStore
    @Environment(AppEnvironment.self) private var environment
    @State private var newIdentifier = ""
    @State private var source: ImportedIPA?
    @State private var isChoosingIPA = false
    @State private var isLoading = false
    @State private var errorMessage: String?

    private var validatedID: String? {
        BundleIdentifierInput.validated(newIdentifier).flatMap { $0 == app.resignedBundleIdentifier ? nil : $0 }
    }

    private var certificate: ImportedCertificateRecord? { app.importedCertificate }

    private var account: SigningAccountSummary? {
        accountStore.accounts.first { $0.hasSavedSession && app.isSignable(by: $0) }
    }

    /// A fresh install: no update queue or GitHub receipts carried over from the original.
    private var standaloneSource: ImportedIPA? {
        guard var value = source else { return nil }
        value.githubImportConfiguration = nil
        value.githubUpdateKey = nil
        value.githubRepositoryURL = nil
        value.isQueuedForUpdate = false
        value.queuedForInstalledAppID = nil
        return value
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Current", value: app.resignedBundleIdentifier)
                    .lineLimit(2)
                    .textSelection(.enabled)
            } footer: {
                Text("Installs a second copy under the new ID. The current app and its data stay until you delete it.")
            }

            BundleIdentifierSection(text: $newIdentifier, defaultIdentifier: app.resignedBundleIdentifier)

            Section {
                if let standaloneSource, let validatedID, certificate != nil || account != nil {
                    NavigationLink {
                        InstallConsoleView(app: standaloneSource, account: certificate == nil ? account : nil,
                            accountStore: accountStore, ipaStore: environment.ipaImportStore, isUpdate: false,
                            onInstalled: nil, certificate: certificate, customBundleIdentifier: validatedID)
                    } label: {
                        Label("Install as \(validatedID)", systemImage: "square.on.square")
                    }
                } else if source == nil {
                    SwiftUI.Button { isChoosingIPA = true } label: { Label("Choose Original IPA", systemImage: "folder") }
                        .disabled(isLoading)
                    if isLoading { ProgressView("Reading IPA…") }
                } else if certificate == nil && account == nil {
                    Text("Sign in to the Apple Account that signed this app first.").foregroundStyle(.secondary)
                }
                if let errorMessage { Text(errorMessage).font(.footnote).foregroundStyle(.red) }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Change Bundle ID")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await accountStore.reload()
            guard source == nil else { return }
            do {
                source = try await environment.ipaImportStore.importedApps().first {
                    app.updateMatchingBundleIdentifiers.contains($0.bundleIdentifier.lowercased())
                }
            } catch { errorMessage = error.localizedDescription }
        }
        .fileImporter(isPresented: $isChoosingIPA, allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data]) { result in
            Task {
                isLoading = true
                defer { isLoading = false }
                do {
                    let candidate = try await environment.ipaImportStore.prepareIPA(from: result.get())
                    guard app.updateMatchingBundleIdentifiers.contains(candidate.bundleIdentifier.lowercased()) else {
                        throw IPAImportError.bundleIdentifierMismatch(app.bundleIdentifier, candidate.bundleIdentifier)
                    }
                    source = candidate
                    errorMessage = nil
                } catch { errorMessage = error.localizedDescription }
            }
        }
    }
}
