import Foundation
import UIKit

/// Per-app choices applied every time SideKick signs the app. Keyed by the app's original
/// bundle ID, which stays the same across re-signs, updates and team suffixes.
enum SideKickAppSettings {
    static let liveActivityInfoKeys = ["NSSupportsLiveActivities", "NSSupportsLiveActivitiesFrequentUpdates"]
    static let didChangeNotification = Notification.Name("SideKick.AppSettingsDidChange")

    private static func blockLiveActivitiesKey(_ bundleIdentifier: String) -> String {
        "sidekick.app-settings.block-live-activities." + bundleIdentifier.lowercased()
    }

    /// The value the installed copy was last signed with. Missing means never blocked.
    private static func signedBlockLiveActivitiesKey(_ bundleIdentifier: String) -> String {
        "sidekick.app-settings.signed-block-live-activities." + bundleIdentifier.lowercased()
    }

    private static func hideNowPlayingKey(_ bundleIdentifier: String) -> String {
        "sidekick.app-settings.hide-now-playing." + bundleIdentifier.lowercased()
    }

    private static func signedHideNowPlayingKey(_ bundleIdentifier: String) -> String {
        "sidekick.app-settings.signed-hide-now-playing." + bundleIdentifier.lowercased()
    }

    private static let redirectNowPlayingPrefix = "sidekick.app-settings.redirect-now-playing."

    private static func redirectNowPlayingKey(_ bundleIdentifier: String) -> String {
        redirectNowPlayingPrefix + bundleIdentifier.lowercased()
    }

    /// Reopen is experimental, so only one app may use it unless the user lifts the limit in
    /// Settings → Advanced.
    static let allowsMultipleReopenAppsKey = "sidekick.now-playing.allow-multiple-apps"

    static var allowsMultipleReopenApps: Bool {
        UserDefaults.standard.bool(forKey: allowsMultipleReopenAppsKey)
    }

    /// Apps that currently report Now Playing, lowercased.
    static func reopenEnabledBundleIdentifiers() -> [String] {
        let defaults = UserDefaults.standard
        return defaults.dictionaryRepresentation().keys
            .filter { $0.hasPrefix(redirectNowPlayingPrefix) && defaults.bool(forKey: $0) }
            .map { String($0.dropFirst(redirectNowPlayingPrefix.count)) }
            .sorted()
    }

    /// Other apps already using reopen, which the one-app limit would conflict with.
    static func otherReopenEnabledBundleIdentifiers(excluding bundleIdentifier: String) -> [String] {
        reopenEnabledBundleIdentifiers().filter { $0 != bundleIdentifier.lowercased() }
    }

    /// Turns reopen off everywhere except `bundleIdentifier`, for "Switch to This App".
    static func makeOnlyReopenApp(_ bundleIdentifier: String) {
        for other in otherReopenEnabledBundleIdentifiers(excluding: bundleIdentifier) {
            UserDefaults.standard.removeObject(forKey: redirectNowPlayingPrefix + other)
        }
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    private static func signedRedirectNowPlayingKey(_ bundleIdentifier: String) -> String {
        "sidekick.app-settings.signed-redirect-now-playing." + bundleIdentifier.lowercased()
    }

    static func blocksLiveActivities(_ bundleIdentifier: String) -> Bool {
        UserDefaults.standard.bool(forKey: blockLiveActivitiesKey(bundleIdentifier))
    }

    static func signedBlocksLiveActivities(_ bundleIdentifier: String) -> Bool {
        UserDefaults.standard.bool(forKey: signedBlockLiveActivitiesKey(bundleIdentifier))
    }

    /// Hides the app from the Now Playing player (lock screen and Dynamic Island) by injecting a
    /// library at signing time. Playback keeps working; its system media controls go away.
    static func hidesNowPlaying(_ bundleIdentifier: String) -> Bool {
        UserDefaults.standard.bool(forKey: hideNowPlayingKey(bundleIdentifier))
    }

    static func signedHidesNowPlaying(_ bundleIdentifier: String) -> Bool {
        UserDefaults.standard.bool(forKey: signedHideNowPlayingKey(bundleIdentifier))
    }

    /// Reports to the shared keychain which app is playing, so a Dynamic Island tap that opens
    /// SideKick can reopen the right app. Injects a reporter library at signing time.
    static func redirectsNowPlaying(_ bundleIdentifier: String) -> Bool {
        UserDefaults.standard.bool(forKey: redirectNowPlayingKey(bundleIdentifier))
    }

    static func signedRedirectsNowPlaying(_ bundleIdentifier: String) -> Bool {
        UserDefaults.standard.bool(forKey: signedRedirectNowPlayingKey(bundleIdentifier))
    }

    /// The chosen settings differ from the installed copy until the app is signed again.
    static func needsResign(_ bundleIdentifier: String) -> Bool {
        guard !bundleIdentifier.isEmpty else { return false }
        return blocksLiveActivities(bundleIdentifier) != signedBlocksLiveActivities(bundleIdentifier)
            || hidesNowPlaying(bundleIdentifier) != signedHidesNowPlaying(bundleIdentifier)
            || redirectsNowPlaying(bundleIdentifier) != signedRedirectsNowPlaying(bundleIdentifier)
    }

    static func setBlocksLiveActivities(_ blocked: Bool, for bundleIdentifier: String) {
        let key = blockLiveActivitiesKey(bundleIdentifier)
        if blocked { UserDefaults.standard.set(true, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    static func setHidesNowPlaying(_ hidden: Bool, for bundleIdentifier: String) {
        let key = hideNowPlayingKey(bundleIdentifier)
        if hidden { UserDefaults.standard.set(true, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    /// How SideKick reopens this app after a Now Playing tap lands on SideKick.
    /// Read when SideKick opens, so changing it needs no re-sign.
    enum AutoReopen: Hashable {
        /// Show an Open button and wait for the user.
        case off
        /// Open the app straight away, with no banner.
        case instant
        /// Show a banner that opens the app after this many seconds unless cancelled.
        case after(seconds: Int)

        static let `default` = AutoReopen.after(seconds: 3)
        static let delayChoices = [1, 2, 3, 5, 10]

        /// Stored as one integer: -1 off, 0 instant, n seconds.
        fileprivate var storedValue: Int {
            switch self {
            case .off: -1
            case .instant: 0
            case .after(let seconds): max(1, seconds)
            }
        }

        fileprivate init(storedValue: Int) {
            switch storedValue {
            case ..<0: self = .off
            case 0: self = .instant
            default: self = .after(seconds: storedValue)
            }
        }
    }

    private static func autoReopenKey(_ bundleIdentifier: String) -> String {
        "sidekick.app-settings.auto-reopen." + bundleIdentifier.lowercased()
    }

    static func autoReopen(_ bundleIdentifier: String) -> AutoReopen {
        guard let value = UserDefaults.standard.object(forKey: autoReopenKey(bundleIdentifier)) as? Int else { return .default }
        return AutoReopen(storedValue: value)
    }

    static func setAutoReopen(_ mode: AutoReopen, for bundleIdentifier: String) {
        UserDefaults.standard.set(mode.storedValue, forKey: autoReopenKey(bundleIdentifier))
    }

    static func setRedirectsNowPlaying(_ redirects: Bool, for bundleIdentifier: String) {
        let key = redirectNowPlayingKey(bundleIdentifier)
        if redirects { UserDefaults.standard.set(true, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    /// Called by the signing pipeline for the app and each of its extensions before the
    /// Info.plist is written. Without NSSupportsLiveActivities, iOS refuses the app's
    /// Live Activities. Returns the value used, which the pipeline records only after
    /// the app installs. Needs device testing.
    ///
    /// Re-signs start from SideKick's stored signed copy, which no longer has the removed
    /// keys. Their original values are kept so turning the setting off restores them.
    @discardableResult
    static func applySigningOverrides(to infoDictionary: inout [String: Any], appBundleIdentifier: String) -> Bool {
        let executable = infoDictionary["CFBundleExecutable"] as? String ?? ""
        let savedKey = "sidekick.app-settings.saved-live-activity-keys." + appBundleIdentifier.lowercased() + "." + executable
        let defaults = UserDefaults.standard
        let blocked = blocksLiveActivities(appBundleIdentifier)
        if blocked {
            var saved = defaults.dictionary(forKey: savedKey) ?? [:]
            for key in liveActivityInfoKeys {
                guard let value = infoDictionary.removeValue(forKey: key) else { continue }
                if saved[key] == nil { saved[key] = value }
            }
            if !saved.isEmpty { defaults.set(saved, forKey: savedKey) }
        } else if let saved = defaults.dictionary(forKey: savedKey) {
            for (key, value) in saved where infoDictionary[key] == nil { infoDictionary[key] = value }
            defaults.removeObject(forKey: savedKey)
        }
        return blocked
    }

    /// Called after the signed app installed, with the values `applySigningOverrides` used.
    static func recordSigned(_ settings: [String: Bool]) {
        guard !settings.isEmpty else { return }
        for (bundleIdentifier, blocked) in settings {
            let key = signedBlockLiveActivitiesKey(bundleIdentifier)
            if blocked { UserDefaults.standard.set(true, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    /// Called after the signed app installed, with the value the tweak injector applied.
    static func recordSignedNowPlaying(_ settings: [String: Bool]) {
        guard !settings.isEmpty else { return }
        for (bundleIdentifier, hidden) in settings {
            let key = signedHideNowPlayingKey(bundleIdentifier)
            if hidden { UserDefaults.standard.set(true, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    static func recordSignedRedirectNowPlaying(_ settings: [String: Bool]) {
        guard !settings.isEmpty else { return }
        for (bundleIdentifier, redirects) in settings {
            let key = signedRedirectNowPlayingKey(bundleIdentifier)
            if redirects { UserDefaults.standard.set(true, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }
}

/// What iOS delivered to SideKick and what SideKick did with it. Only the link's scheme
/// and host are kept, never paths or query values. Shown in Settings → Diagnostics.
enum SideKickLinkLog {
    struct Entry: Codable, Identifiable, Sendable {
        var id = UUID()
        let date: Date
        let summary: String
    }

    private static let key = "sidekick.diagnostics.incoming-links"
    private static let limit = 30

    static func record(_ summary: String) {
        var entries = all()
        entries.append(Entry(date: .now, summary: summary))
        if entries.count > limit { entries.removeFirst(entries.count - limit) }
        if let data = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(data, forKey: key) }
    }

    static func all() -> [Entry] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    static func clear() { UserDefaults.standard.removeObject(forKey: key) }

    static func describe(_ url: URL) -> String {
        if url.isFileURL { return "file" }
        let scheme = url.scheme?.lowercased() ?? "no scheme"
        guard let host = url.host?.lowercased(), !host.isEmpty else { return scheme + ":" }
        return scheme + "://" + host
    }

    static func recordActivities(_ activities: Set<NSUserActivity>, source: String) {
        for activity in activities { recordActivity(activity, source: source) }
    }

    static func recordActivity(_ activity: NSUserActivity, source: String) {
        var summary = "\(source): activity \(activity.activityType)"
        if let url = activity.webpageURL { summary += " · \(describe(url))" }
        record(summary)
    }
}

/// An app signed with a single-App-ID profile tells iOS it is the app that owns that App ID,
/// so its Live Activity and Dynamic Island taps open that app (often SideKick) instead.
/// The tap still carries the app's own link, such as `spotify:`. SideKick hands any link
/// whose scheme it doesn't own back to iOS, which opens the app that registered it.
@MainActor
enum SideKickForeignLink {
    private static var lastForwarded: (url: URL, date: Date)?
    private static var pending: URL?
    private static var activeObserver: NSObjectProtocol?

    @discardableResult
    static func handle(_ url: URL) -> Bool {
        guard !url.isFileURL, let scheme = url.scheme?.lowercased(),
              scheme != "http", scheme != "https", !ownSchemes.contains(scheme) else { return false }
        // If iOS routes the same link straight back here, stop instead of bouncing forever.
        if let last = lastForwarded, last.url == url, Date().timeIntervalSince(last.date) < 5 {
            SideKickLinkLog.record("Skipped \(SideKickLinkLog.describe(url)): came straight back")
            return true
        }
        // iOS can ignore open requests from an app that isn't active yet, as on a cold start.
        if UIApplication.shared.applicationState == .active {
            forward(url)
        } else {
            pending = url
            if activeObserver == nil {
                activeObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                    object: nil, queue: .main) { _ in
                    Task { @MainActor in forwardPending() }
                }
            }
        }
        return true
    }

    private static func forwardPending() {
        guard let url = pending else { return }
        pending = nil
        forward(url)
    }

    private static func forward(_ url: URL) {
        lastForwarded = (url, Date())
        let description = SideKickLinkLog.describe(url)
        UIApplication.shared.open(url, options: [:]) { opened in
            SideKickLinkLog.record(opened ? "Forwarded \(description)" : "iOS didn’t open \(description)")
        }
    }

    private static let ownSchemes: Set<String> = {
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        return Set(types.flatMap { ($0["CFBundleURLSchemes"] as? [String]) ?? [] }.map { $0.lowercased() })
    }()
}

/// A bundle ID typed by the user. Empty means "keep the default".
enum BundleIdentifierInput {
    /// The trimmed ID when it's a valid bundle ID (letters, digits, hyphens and dots,
    /// at least two non-empty parts), otherwise `nil`.
    static func validated(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard value.count <= 155, parts.count >= 2, parts.allSatisfy({ !$0.isEmpty }),
              value.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "." || $0 == "-" })
        else { return nil }
        return value
    }

    /// App IDs of imported certificates whose profile covers exactly one app. Signing an app
    /// with that ID makes its lock screen and Live Activity taps open the app itself.
    struct CertificateAppID: Identifiable, Hashable {
        let name: String
        let appID: String
        var id: String { appID }
    }

    @MainActor static var certificateAppIDs: [CertificateAppID] {
        var seen = Set<String>()
        return ImportedCertificateStore.shared.certificates.compactMap { record in
            guard let appID = record.profile?.appIdentifier, !appID.contains("*"), seen.insert(appID).inserted else { return nil }
            return CertificateAppID(name: record.name, appID: appID)
        }
    }
}
