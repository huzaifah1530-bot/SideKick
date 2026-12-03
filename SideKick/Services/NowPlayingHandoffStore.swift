import Foundation
import Security

/// Reads the Now Playing note left in the shared keychain by apps carrying the injected reporter
/// library. The item lives in the app's default keychain group, which every app signed with the
/// same single-App-ID certificate shares, so the matching SideKick copy can read it. SideKick
/// only reads and clears; the reporter library writes. Needs device testing.
enum NowPlayingHandoffStore {
    static let service = "com.sidekick.nowplaying"
    static let account = "current"

    static func read() -> NowPlayingHandoff? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        query.removeValue(forKey: kSecReturnData as String)
        return NowPlayingHandoff(data: data)
    }

    static func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
