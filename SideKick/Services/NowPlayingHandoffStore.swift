import Foundation
import Security
import SideSign

/// Reads the Now Playing note left in the shared keychain by apps carrying the injected reporter
/// library. An app may only use an access group its signature permits: the groups in its
/// `keychain-access-groups` entitlement plus its `application-identifier`. Apps like Spotify
/// declare their own groups, so the only group both the app and SideKick reach is the
/// application-identifier they share from a single-App-ID profile. Several candidates are tried
/// because a copy signed with a different identity won't share that group at all.
/// SideKick only reads and clears; the reporter library writes. Needs device testing.
enum NowPlayingHandoffStore {
    static let service = "com.sidekick.nowplaying"
    static let account = "current"

    /// The group recorded when SideKick last signed an app with the reporter.
    static var recordedGroup: String? {
        UserDefaults.standard.string(forKey: SideKickTweakInjector.keychainGroupDefaultsKey)
    }

    /// SideKick's own signed `application-identifier`, always one of its permitted groups.
    static var ownApplicationIdentifier: String? {
        ALTApplication(fileURL: Bundle.Info.activeBundleURL)?.provisioningProfile?
            .entitlements[ALTEntitlement.applicationIdentifier] as? String
    }

    /// Groups to try in order; `nil` means SideKick's default group.
    static var candidateGroups: [String?] {
        var groups: [String?] = []
        if let recordedGroup { groups.append(recordedGroup) }
        if let own = ownApplicationIdentifier, !groups.contains(where: { $0 == own }) { groups.append(own) }
        groups.append(nil)
        return groups
    }

    static func read() -> NowPlayingHandoff? { readReportingStatus().note }

    /// Reads the note and reports what each group lookup returned, for on-device diagnostics.
    static func readReportingStatus() -> (note: NowPlayingHandoff?, attempts: [(group: String?, status: OSStatus)]) {
        var attempts: [(group: String?, status: OSStatus)] = []
        for group in candidateGroups {
            var query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]
            if let group { query[kSecAttrAccessGroup as String] = group }
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            attempts.append((group, status))
            if status == errSecSuccess, let data = result as? Data, let note = NowPlayingHandoff(data: data) {
                return (note, attempts)
            }
        }
        return (nil, attempts)
    }

    static func clear() {
        for group in candidateGroups {
            var query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
            ]
            if let group { query[kSecAttrAccessGroup as String] = group }
            SecItemDelete(query as CFDictionary)
        }
    }

    /// Writes and deletes a throwaway item to prove whether SideKick may use `group` at all.
    /// A missing-entitlement result means this copy of SideKick isn't signed into that group,
    /// so it can never read notes written there.
    static func probe(group: String?) -> OSStatus {
        var base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "probe",
        ]
        if let group { base[kSecAttrAccessGroup as String] = group }
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data("probe".utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(add as CFDictionary, nil)
        SecItemDelete(base as CFDictionary)
        return status
    }

    static func describe(_ status: OSStatus) -> String {
        switch status {
        case errSecSuccess: "ok"
        case errSecItemNotFound: "no item"
        case errSecMissingEntitlement: "not permitted (\(status))"
        default: "status \(status)"
        }
    }

    static func describe(_ group: String?) -> String { group ?? "default group" }

    static func summary(_ attempts: [(group: String?, status: OSStatus)]) -> String {
        attempts.map { "\(describe($0.group)): \(describe($0.status))" }.joined(separator: ", ")
    }
}
