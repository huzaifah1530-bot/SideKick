import SwiftUI
import CoreData
import Combine
import UIKit

struct ContentView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var isForeground = false
    @State private var selectedTab = 0
    @State private var openedDownload: OpenedDownload?
    @State private var completedUpdate: UpdateSuccessRecord?
    @State private var refreshFailure: RefreshFailureReport?
    @State private var handoff: LiveContainerHandoffRecord?
    @State private var nowPlayingRedirect: NowPlayingRedirect?
    private var appearance: AppearanceSettings { AppearanceSettings.shared }
    @State private var setupStatus = SetupStatus()
    @StateObject private var unsavedSettings = UnsavedSettingsCoordinator.shared

    var body: some View {
        Group {
            if case .ready = environment.databaseState {
                if setupStatus.isReady {
                    TabView(selection: Binding(get: { selectedTab }, set: { tab in
                        guard tab != selectedTab else { return }
                        unsavedSettings.requestNavigation { selectedTab = tab }
                    })) {
                        Tab("Apps", systemImage: "app.badge.checkmark", value: 0) {
                            HomeView(viewModel: HomeViewModel(store: environment.ipaImportStore))
                        }
                        Tab("Accounts", systemImage: "person.crop.circle", value: 1) {
                            AccountsView(showsNavigationStack: true)
                        }
                        Tab("Settings", systemImage: "gear", value: 2) {
                            SettingsView()
                        }
                    }
                    .onAppear(perform: installTabReselectGuard)
                    .refreshActivityAccessory(environment.refreshActivity) {
                        unsavedSettings.requestNavigation { selectedTab = 0 }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        ActiveDownloadsButton { id in openedDownload = OpenedDownload(id: id) }
                            .padding(.trailing, Spacing.m)
                            .padding(.bottom, 72)
                            .animation(.smooth, value: environment.githubUpdateDownloads.activeJobIDs)
                            .animation(.smooth, value: environment.importDownloads.activeJobIDs)
                    }
                    .overlay(alignment: .top) {
                        if let redirect = nowPlayingRedirect {
                            NowPlayingRedirectBanner(appName: redirect.name, delay: redirect.delay,
                                open: { openNowPlaying(redirect) }, dismiss: { nowPlayingRedirect = nil })
                                .padding(.horizontal, Spacing.m)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .animation(.smooth, value: nowPlayingRedirect)
                    .sheet(item: $completedUpdate, onDismiss: { checkCompletedUpdate() }) { record in
                        UpdateSuccessSheet(record: record)
                            .onAppear { UpdateSuccessRecord.remove(record) }
                    }
                    .sheet(item: $refreshFailure) { report in
                        RefreshFailureSheet(report: report)
                    }
                    .sheet(item: $handoff) { record in
                        LiveContainerHandoffSheet(record: record)
                    }
                    .onChange(of: environment.installedApps.map { "\($0.id)|\($0.version)|\($0.buildVersion)" }) { _, _ in
                        checkCompletedUpdate()
                    }
                    .onAppear {
                        checkCompletedUpdate()
                        checkLiveContainerHandoff()
                        checkNowPlayingRedirect()
                        if let report = RefreshFailureReport.consumePendingTap() { refreshFailure = report }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: RefreshFailureReport.tappedNotification)) { _ in
                        if let report = RefreshFailureReport.consumePendingTap() { refreshFailure = report }
                    }
                    .sheet(item: $openedDownload) { item in
                        NavigationStack {
                            downloadPage(item.id)
                                .toolbar {
                                    ToolbarItem(placement: .cancellationAction) {
                                        SwiftUI.Button("Done") { openedDownload = nil }
                                    }
                                }
                        }
                    }
                } else {
                    RequiredSetupView(status: setupStatus)
                }
            } else {
                databaseStatusView
            }
        }
        .task {
            // The shipping root is hosted by UIKit, not a SwiftUI App/Scene.
            // Its scenePhase environment can remain at the default background.
            isForeground = UIApplication.shared.applicationState != .background
            if isForeground { environment.resumeGitHubChecks() }
            else { environment.pauseGitHubChecks() }
            await environment.startDatabase()
            if case .ready = environment.databaseState { await setupStatus.refresh() }
            await GitHubAccountSession.refreshIfNeeded()
        }
        .tint(appearance.accent)
        .preferredColorScheme(appearance.mode.colorScheme)
        .onAppear(perform: applyWindowTint)
        .alert("Save changes?", isPresented: $unsavedSettings.isPresented) {
            SwiftUI.Button("Save") { Task { await unsavedSettings.saveAndLeave() } }
                .keyboardShortcut(.defaultAction)
            SwiftUI.Button("Don’t Save") { unsavedSettings.discardAndLeave() }
            SwiftUI.Button("Keep Editing", role: .cancel) { unsavedSettings.stay() }
        } message: {
            Text("Your changes haven’t been saved.")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            isForeground = false
            environment.pauseGitHubChecks()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            isForeground = true
            checkLiveContainerHandoff()
            checkNowPlayingRedirect()
            Task { await GitHubAccountSession.refreshIfNeeded() }
            environment.resumeGitHubChecks()
            guard case .ready = environment.databaseState else { return }
            Task {
                await environment.reloadLocalCatalogues()
                environment.rescanLiveContainerApps()
            }
            Task { await setupStatus.refresh() }
        }
        .task(id: isForeground) {
            guard isForeground else { return }
            while !Task.isCancelled {
                // Automatic checks are bounded to avoid exhausting GitHub's
                // unauthenticated quota. Explicit refresh always checks now.
                do { try await Task.sleep(for: .seconds(900)) }
                catch { return }
                guard !Task.isCancelled else { return }
                environment.requestGitHubUpdateCheck()
            }
        }
        .onChange(of: selectedTab) { _, tab in
            guard tab == 0, case .ready = environment.databaseState else { return }
            environment.rescanLiveContainerApps()
            Task { await environment.reloadLocalCatalogues() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sideKickGitHubSettingsDidChange)
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)) { _ in
                Task { await environment.gitHubSettingsChanged() }
            }
        .onReceive(NotificationCenter.default.publisher(for: .sideKickLiveContainerDidChange)) { _ in
            Task { await environment.reloadLiveContainerCatalogue() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sideKickLiveContainerCheckRequested)) { _ in
            environment.rescanLiveContainerApps()
        }
        .onReceive(NotificationCenter.default.publisher(for: GitHubUpdateNotificationRouteStore.tappedNotification)) { _ in
            unsavedSettings.requestNavigation { selectedTab = 0 }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSManagedObjectContextObjectsDidChange)
            .filter { notification in
                guard let context = notification.object as? NSManagedObjectContext,
                      context === DatabaseManager.shared.viewContext else { return false }
                if notification.userInfo?[NSInvalidatedAllObjectsKey] != nil { return true }
                return [NSInsertedObjectsKey, NSUpdatedObjectsKey, NSDeletedObjectsKey].contains { key in
                    (notification.userInfo?[key] as? Set<NSManagedObject>)?.contains { $0 is InstalledApp } == true
                }
            }
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)) { _ in
                Task { await environment.reloadLocalCatalogues() }
            }
    }

    /// Ask once per return, and only when nothing else is being presented.
    private func checkLiveContainerHandoff() {
        guard handoff == nil, completedUpdate == nil, refreshFailure == nil, openedDownload == nil,
              let record = LiveContainerHandoffRecord.pending(),
              record.sharedAt < .now.addingTimeInterval(-3) else { return }
        handoff = record
    }

    private static let handledNowPlayingKey = "sidekick.now-playing.last-handled"

    /// If a Dynamic Island tap opened SideKick while an opted-in app was playing, offer to reopen
    /// that app. The app left a note in the shared keychain via its injected reporter library.
    private func checkNowPlayingRedirect() {
        guard nowPlayingRedirect == nil, completedUpdate == nil, refreshFailure == nil,
              handoff == nil, openedDownload == nil else { return }
        let lookup = NowPlayingHandoffStore.readReportingStatus()
        guard let note = lookup.note else {
            SideKickLinkLog.record("Now Playing: no note · " + NowPlayingHandoffStore.summary(lookup.attempts))
            return
        }
        guard note.isFresh() else {
            SideKickLinkLog.record("Now Playing: note from \(note.bundleID) is stale")
            return
        }
        guard SideKickAppSettings.signedRedirectsNowPlaying(note.bundleID) else {
            SideKickLinkLog.record("Now Playing: \(note.bundleID) is not opted in")
            return
        }
        guard note.bundleID.lowercased() != (Bundle.main.bundleIdentifier ?? "").lowercased(), let url = note.openURL else { return }
        let timestamp = note.timestamp.timeIntervalSince1970
        // Offer once per note, so returning to SideKick later doesn't keep prompting.
        guard timestamp != UserDefaults.standard.double(forKey: Self.handledNowPlayingKey) else { return }
        UserDefaults.standard.set(timestamp, forKey: Self.handledNowPlayingKey)
        let name = environment.installedApps.first { $0.updateMatchingBundleIdentifiers.contains(note.bundleID.lowercased()) }?.name ?? note.bundleID
        switch SideKickAppSettings.autoReopen(note.bundleID) {
        case .instant:
            SideKickLinkLog.record("Now Playing: opening \(name) via \(note.scheme): instantly")
            UIApplication.shared.open(url)
        case .after(let seconds):
            SideKickLinkLog.record("Now Playing: opening \(name) via \(note.scheme): in \(seconds) s")
            nowPlayingRedirect = NowPlayingRedirect(id: timestamp, name: name, url: url, delay: seconds)
        case .off:
            SideKickLinkLog.record("Now Playing: offering to open \(name) via \(note.scheme):")
            nowPlayingRedirect = NowPlayingRedirect(id: timestamp, name: name, url: url, delay: nil)
        }
    }

    private func openNowPlaying(_ redirect: NowPlayingRedirect) {
        nowPlayingRedirect = nil
        UIApplication.shared.open(redirect.url)
    }

    private func checkCompletedUpdate() {
        guard completedUpdate == nil else { return }
        completedUpdate = UpdateSuccessRecord.completed(installed: environment.installedApps.map {
            (bundleIdentifier: $0.id, version: $0.version, build: $0.buildVersion)
        })
    }

    @ViewBuilder
    private func downloadPage(_ id: String) -> some View {
        if id.hasPrefix("import:"), let uuid = UUID(uuidString: String(id.dropFirst(7))) {
            ImportDownloadPage(jobID: uuid)
        } else if let candidate = environment.githubUpdateDownloads.candidates[id] {
            if candidate.targetKind == .liveContainer {
                LiveContainerGuestDetailView(guestID: candidate.bundleIdentifier)
            } else if let app = environment.installedApps.first(where: { $0.id == candidate.bundleIdentifier }) {
                GitHubUpdateDetailView(candidate: candidate, app: app)
            } else {
                ContentUnavailableView("App Not Found", systemImage: "app.dashed",
                    description: Text("The app this download was for is no longer installed."))
            }
        } else {
            ContentUnavailableView("Download Finished", systemImage: "checkmark.circle")
        }
    }

    /// UIKit-presented alerts, menus and share sheets read the window tint, not SwiftUI's.
    private func applyWindowTint() {
        AppearanceSettings.shared.applyToWindows()
        installTabReselectGuard()
    }

    /// The tab bar is created after the first layout pass, so retry briefly until it exists.
    private func installTabReselectGuard() {
        Task { @MainActor in
            for _ in 0..<10 {
                let windows = UIApplication.shared.connectedScenes
                    .compactMap { $0 as? UIWindowScene }
                    .flatMap(\.windows)
                TabReselectGuard.install(in: windows)
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    @ViewBuilder
    private var databaseStatusView: some View {
        switch environment.databaseState {
        case .starting:
            ProgressView("Opening SideKick…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.sideKickCanvas)
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn’t Open SideKick’s Data", systemImage: "externaldrive.badge.exclamationmark")
            } description: {
                VStack(spacing: Spacing.xs) {
                    Text("Nothing has been reset. Try again, or restart the app.")
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            } actions: {
                SwiftUI.Button {
                    Task {
                        await environment.startDatabase()
                        if case .ready = environment.databaseState { await setupStatus.refresh() }
                    }
                } label: {
                    Text("Try Again").font(.headline).padding(.horizontal, Spacing.l)
                }
                .primaryActionStyle()
            }
            .background(Color.sideKickCanvas)
        case .ready:
            EmptyView()
        }
    }
}

private struct OpenedDownload: Identifiable {
    let id: String
}

private struct NowPlayingRedirect: Identifiable, Equatable {
    let id: Double
    let name: String
    let url: URL
    /// Seconds before opening automatically, or `nil` to wait for the Open button.
    let delay: Int?
}

/// A top banner shown when a Now Playing tap opened SideKick instead of the playing app.
/// With a delay it opens the app after a cancellable countdown; without one it waits for Open.
private struct NowPlayingRedirectBanner: View {
    let appName: String
    let delay: Int?
    let open: () -> Void
    let dismiss: () -> Void
    @State private var secondsLeft: Int

    init(appName: String, delay: Int?, open: @escaping () -> Void, dismiss: @escaping () -> Void) {
        self.appName = appName
        self.delay = delay
        self.open = open
        self.dismiss = dismiss
        _secondsLeft = State(initialValue: delay ?? 0)
    }

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: "music.note")
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text("Open \(appName)?")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(delay != nil ? "Opening in \(secondsLeft)…" : "It was playing in the background.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: Spacing.s)
            SwiftUI.Button("Open", action: open)
                .font(.subheadline.weight(.semibold))
            SwiftUI.Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(radius: 8, y: 2)
        .task {
            guard delay != nil else { return }
            while secondsLeft > 0 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                secondsLeft -= 1
            }
            open()
        }
    }
}

extension RefreshFailureReport: Identifiable {
    var id: Date { date }
}
