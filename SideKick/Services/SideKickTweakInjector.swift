import CoreData
import Foundation

/// Attaches (or removes) SideKick's injected libraries to an app being signed:
///  - SuppressNowPlaying: stops the app reporting what it plays, hiding it from the lock screen
///    and Dynamic Island while audio keeps working.
///  - ReportNowPlaying: writes a shared-keychain note naming the playing app, so a Dynamic Island
///    tap that opens SideKick can reopen the right app.
///
/// Called on the staged `App.app` during signing, before SideSign signs the bundle, so the copied
/// library and the patched executable are both covered by the signature. Needs device testing.
enum SideKickTweakInjector {
    static let suppressDylib = "SuppressNowPlaying.dylib"
    static let reportDylib = "ReportNowPlaying.dylib"

    /// Returns the value applied, so the pipeline can record it only after the app installs.
    @discardableResult
    static func applyNowPlayingSetting(appBundleURL: URL, appBundleIdentifier: String,
                                       sourceURL: URL? = nil, fileManager: FileManager = .default) -> Bool {
        apply(enabled: SideKickAppSettings.hidesNowPlaying(appBundleIdentifier),
              dylibName: suppressDylib, appBundleURL: appBundleURL, sourceURL: sourceURL, fileManager: fileManager)
    }

    /// Key under which the shared keychain access group is stored, for the reader to use.
    static let keychainGroupDefaultsKey = "sidekick.now-playing.keychain-group"
    static let reporterConfigName = "SideKickNowPlaying.plist"

    @discardableResult
    static func applyNowPlayingReporter(appBundleURL: URL, appBundleIdentifier: String,
                                        keychainGroup: String? = nil,
                                        sourceURL: URL? = nil, fileManager: FileManager = .default) -> Bool {
        let enabled = SideKickAppSettings.redirectsNowPlaying(appBundleIdentifier)
        let configURL = appBundleURL.appendingPathComponent(reporterConfigName)
        try? fileManager.removeItem(at: configURL)
        // The app and SideKick must agree on one keychain group; the profile's application-identifier
        // is the only group both reach. Write it for the reporter and keep it for the reader.
        if enabled, let group = keychainGroup, !group.isEmpty {
            if let data = try? PropertyListSerialization.data(fromPropertyList: ["keychainGroup": group], format: .xml, options: 0) {
                try? data.write(to: configURL)
            }
            UserDefaults.standard.set(group, forKey: keychainGroupDefaultsKey)
        }
        return apply(enabled: enabled, dylibName: reportDylib, appBundleURL: appBundleURL, sourceURL: sourceURL, fileManager: fileManager)
    }

    /// Packaged into SideKick.app by CI (see the Package IPA step).
    static func defaultSourceURL(for dylibName: String) -> URL {
        Bundle.main.bundleURL.appendingPathComponent("SideKickTweaks/\(dylibName)")
    }

    /// Always removes any prior copy first, so toggling off never leaves a dangling load command
    /// that would crash the app at launch.
    private static func apply(enabled: Bool, dylibName: String, appBundleURL: URL,
                              sourceURL: URL?, fileManager: FileManager) -> Bool {
        let loadPath = "@executable_path/Frameworks/\(dylibName)"
        guard let executableURL = mainExecutableURL(in: appBundleURL, fileManager: fileManager) else { return enabled }
        let frameworks = appBundleURL.appendingPathComponent("Frameworks", isDirectory: true)
        let destination = frameworks.appendingPathComponent(dylibName)

        stripLoadCommand(loadPath, at: executableURL)
        try? fileManager.removeItem(at: destination)

        guard enabled else { return false }

        let source = sourceURL ?? defaultSourceURL(for: dylibName)
        guard fileManager.fileExists(atPath: source.path) else {
            print("[SideKick] Injected library missing at \(source.path); signing without it.")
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
            print("[SideKick] Could not attach \(dylibName): \(error)")
            try? fileManager.removeItem(at: destination)
            stripLoadCommand(loadPath, at: executableURL)
            return false
        }
    }

    private static func stripLoadCommand(_ loadPath: String, at executableURL: URL) {
        guard let data = try? Data(contentsOf: executableURL),
              case .removed(let patched) = (try? MachODylibInserter.remove(dylibPath: loadPath, from: data)) ?? .notPresent else { return }
        try? patched.write(to: executableURL)
    }

    /// What an installed app bundle actually carries, so a silent fallback during signing
    /// (no load-command room, or a missing library) is visible instead of looking like a
    /// working library that does nothing.
    enum Attachment: String {
        case attached = "Attached"
        case missing = "Not attached"
        case fileOnly = "Copied but not linked"
        case commandOnly = "Linked but file missing"
        case unknown = "Unknown"
    }

    static func attachment(of dylibName: String, inAppAt appBundleURL: URL,
                           fileManager: FileManager = .default) -> Attachment {
        guard let executableURL = mainExecutableURL(in: appBundleURL, fileManager: fileManager),
              let data = try? Data(contentsOf: executableURL) else { return .unknown }
        let hasFile = fileManager.fileExists(atPath: appBundleURL
            .appendingPathComponent("Frameworks", isDirectory: true)
            .appendingPathComponent(dylibName).path)
        let hasCommand = MachODylibInserter.contains(dylibPath: "@executable_path/Frameworks/\(dylibName)", in: data)
        switch (hasFile, hasCommand) {
        case (true, true): return .attached
        case (false, false): return .missing
        case (true, false): return .fileOnly
        case (false, true): return .commandOnly
        }
    }

    /// One line per app with reopen enabled, describing what its installed copy carries.
    @MainActor
    static func reporterAttachmentSummaries() async -> [String] {
        let enabled = Set(SideKickAppSettings.reopenEnabledBundleIdentifiers())
        guard !enabled.isEmpty else { return ["No app has reopen enabled"] }
        let context = DatabaseManager.shared.viewContext
        let apps: [(name: String, fileURL: URL)] = await context.perform {
            ((try? context.fetch(InstalledApp.fetchRequest())) ?? [])
                .filter { enabled.contains($0.bundleIdentifier.lowercased()) }
                .map { (name: $0.name, fileURL: $0.fileURL) }
        }
        guard !apps.isEmpty else { return ["Reopen is on, but no matching installed app was found"] }
        return apps.map { "\($0.name): \(attachment(of: reportDylib, inAppAt: $0.fileURL).rawValue)" }
    }

    /// The reporter's state in the copy of `identifier` that SideKick has on disk.
    @MainActor
    static func reporterAttachment(forResignedBundleIdentifier identifier: String) async -> Attachment {
        let context = DatabaseManager.shared.viewContext
        let fileURL: URL? = await context.perform {
            (try? context.fetch(InstalledApp.fetchRequest()))?
                .first { $0.resignedBundleIdentifier == identifier }?.fileURL
        }
        guard let fileURL else { return .unknown }
        return attachment(of: reportDylib, inAppAt: fileURL)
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
