import Foundation

/// Attaches (or removes) SideKick's "Hide from Now Playing" library to an app being signed.
/// The library is a small Mach-O that stops the app reporting what it's playing, so iOS drops it
/// from the lock screen and Dynamic Island while audio keeps working. Needs device testing.
///
/// Called on the staged `App.app` during signing, before SideSign signs the bundle, so the copied
/// library and the patched executable are both covered by the signature.
enum SideKickTweakInjector {
    static let dylibName = "SuppressNowPlaying.dylib"
    static let loadPath = "@executable_path/Frameworks/\(dylibName)"

    /// Packaged into SideKick.app by CI (see the Package IPA step).
    static func defaultSourceURL() -> URL {
        Bundle.main.bundleURL.appendingPathComponent("SideKickTweaks/\(dylibName)")
    }

    /// Returns the value applied, so the pipeline can record it only after the app installs.
    /// Always removes any prior copy first, so toggling off never leaves a dangling load command
    /// that would crash the app at launch.
    @discardableResult
    static func applyNowPlayingSetting(appBundleURL: URL, appBundleIdentifier: String,
                                       sourceURL: URL? = nil,
                                       fileManager: FileManager = .default) -> Bool {
        let wanted = SideKickAppSettings.hidesNowPlaying(appBundleIdentifier)
        guard let executableURL = mainExecutableURL(in: appBundleURL, fileManager: fileManager) else { return wanted }
        let frameworks = appBundleURL.appendingPathComponent("Frameworks", isDirectory: true)
        let destination = frameworks.appendingPathComponent(dylibName)

        // Start from a clean state regardless of what the staged bundle carried.
        stripLoadCommand(at: executableURL)
        try? fileManager.removeItem(at: destination)

        guard wanted else { return false }

        let source = sourceURL ?? defaultSourceURL()
        guard fileManager.fileExists(atPath: source.path) else {
            print("[SideKick] Hide-from-Now-Playing library missing at \(source.path); signing without it.")
            return false
        }
        do {
            try fileManager.createDirectory(at: frameworks, withIntermediateDirectories: true)
            try fileManager.copyItem(at: source, to: destination)
            let data = try Data(contentsOf: executableURL)
            if case .inserted(let patched) = try MachODylibInserter.insert(dylibPath: loadPath, into: data) {
                try patched.write(to: executableURL)
            }
            return true
        } catch {
            // Don't fail the whole install over a cosmetic setting; leave the app loadable.
            print("[SideKick] Could not attach the Hide-from-Now-Playing library: \(error)")
            try? fileManager.removeItem(at: destination)
            stripLoadCommand(at: executableURL)
            return false
        }
    }

    private static func stripLoadCommand(at executableURL: URL) {
        guard let data = try? Data(contentsOf: executableURL),
              case .removed(let patched) = (try? MachODylibInserter.remove(dylibPath: loadPath, from: data)) ?? .notPresent else { return }
        try? patched.write(to: executableURL)
    }

    private static func mainExecutableURL(in appBundleURL: URL, fileManager: FileManager) -> URL? {
        let infoURL = appBundleURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let executable = plist["CFBundleExecutable"] as? String, !executable.isEmpty else { return nil }
        let url = appBundleURL.appendingPathComponent(executable)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }
}
