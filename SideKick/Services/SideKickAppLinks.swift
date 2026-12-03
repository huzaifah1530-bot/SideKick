import Foundation
import UIKit

/// Per-app choices applied every time SideKick signs the app. Keyed by the app's original
/// bundle ID, which stays the same across re-signs, updates and team suffixes.
enum SideKickAppSettings {
    static let liveActivityInfoKeys = ["NSSupportsLiveActivities", "NSSupportsLiveActivitiesFrequentUpdates"]

    private static func blockLiveActivitiesKey(_ bundleIdentifier: String) -> String {
        "sidekick.app-settings.block-live-activities." + bundleIdentifier.lowercased()
    }

    static func blocksLiveActivities(_ bundleIdentifier: String) -> Bool {
        UserDefaults.standard.bool(forKey: blockLiveActivitiesKey(bundleIdentifier))
    }

    static func setBlocksLiveActivities(_ blocked: Bool, for bundleIdentifier: String) {
        let key = blockLiveActivitiesKey(bundleIdentifier)
        if blocked { UserDefaults.standard.set(true, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
    }

    /// Called by the signing pipeline for the app and each of its extensions before the
    /// Info.plist is written. Without NSSupportsLiveActivities, iOS refuses the app's
    /// Live Activities, which also keeps it out of the Dynamic Island. Needs device testing.
    ///
    /// Re-signs start from SideKick's stored signed copy, which no longer has the removed
    /// keys. Their original values are kept so turning the setting off restores them.
    static func applySigningOverrides(to infoDictionary: inout [String: Any], appBundleIdentifier: String) {
        let executable = infoDictionary["CFBundleExecutable"] as? String ?? ""
        let savedKey = "sidekick.app-settings.saved-live-activity-keys." + appBundleIdentifier.lowercased() + "." + executable
        let defaults = UserDefaults.standard
        if blocksLiveActivities(appBundleIdentifier) {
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
    }
}

/// An app signed with a single-App-ID profile tells iOS it is the app that owns that App ID,
/// so its Live Activity and Dynamic Island taps open that app (often SideKick) instead.
/// The tap still carries the app's own link, such as `spotify:`. SideKick hands any link
/// whose scheme it doesn't own back to iOS, which opens the app that registered it.
@MainActor
enum SideKickForeignLink {
    private static var lastForwarded: (url: URL, date: Date)?

    @discardableResult
    static func handle(_ url: URL) -> Bool {
        guard !url.isFileURL, let scheme = url.scheme?.lowercased(),
              scheme != "http", scheme != "https", !ownSchemes.contains(scheme) else { return false }
        // If iOS routes the same link straight back here, stop instead of bouncing forever.
        if let last = lastForwarded, last.url == url, Date().timeIntervalSince(last.date) < 5 { return true }
        lastForwarded = (url, Date())
        UIApplication.shared.open(url, options: [:]) { opened in
            if !opened { print("[SideKick] No app opened the forwarded link with scheme \(scheme).") }
        }
        return true
    }

    private static let ownSchemes: Set<String> = {
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        return Set(types.flatMap { ($0["CFBundleURLSchemes"] as? [String]) ?? [] }.map { $0.lowercased() })
    }()
}
