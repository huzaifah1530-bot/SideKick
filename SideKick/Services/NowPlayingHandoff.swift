import Foundation

/// A note left by an app (via the injected reporter library) saying it is the Now Playing app.
/// Apps signed with the same single-App-ID certificate share a default keychain group, so the
/// matching SideKick copy can read the latest note when a Dynamic Island tap opens it instead
/// of the app. The JSON keys are shared with the Objective-C reporter, so keep them stable.
/// Needs device testing.
struct NowPlayingHandoff: Equatable {
    let bundleID: String
    let scheme: String
    let timestamp: Date

    enum Keys {
        static let bundleID = "b"
        static let scheme = "s"
        static let timestamp = "t"
    }

    init(bundleID: String, scheme: String, timestamp: Date) {
        self.bundleID = bundleID
        self.scheme = scheme
        self.timestamp = timestamp
    }

    init?(data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let bundleID = object[Keys.bundleID] as? String, !bundleID.isEmpty,
              let scheme = object[Keys.scheme] as? String, !scheme.isEmpty,
              let epoch = object[Keys.timestamp] as? Double else { return nil }
        self.bundleID = bundleID
        self.scheme = scheme
        self.timestamp = Date(timeIntervalSince1970: epoch)
    }

    func jsonData() -> Data? {
        try? JSONSerialization.data(withJSONObject: [
            Keys.bundleID: bundleID,
            Keys.scheme: scheme,
            Keys.timestamp: timestamp.timeIntervalSince1970,
        ])
    }

    /// The deep link that opens the reporting app.
    var openURL: URL? { URL(string: scheme + "://") }

    /// iOS tells SideKick nothing about a Now Playing tap, so a fresh note is what stands in for
    /// "this app is playing right now". The reporter rewrites the note every 10 seconds while
    /// playing and deletes it when playback stops, so the window only needs to cover one refresh
    /// plus a margin. A longer window would offer to reopen an app that has already stopped.
    static let freshnessWindow: TimeInterval = 25

    func isFresh(now: Date = .now, within seconds: TimeInterval = NowPlayingHandoff.freshnessWindow) -> Bool {
        let age = now.timeIntervalSince(timestamp)
        return age >= 0 && age <= seconds
    }
}
