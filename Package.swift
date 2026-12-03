// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SideKickCore",
    platforms: [.macOS(.v13)],
    products: [.library(name: "SideKickCore", targets: ["SideKickCore"])],
    targets: [
        .target(name: "SideKickCore", path: "SideKick", exclude: [
            "App", "Assets.xcassets", "Brand", "Components", "DesignSystem", "ViewModels", "Views", "Info.plist",
            "Services/AppSharingService.swift", "Services/DailyRefreshShortcut.swift", "Services/ExpirationNotificationScheduler.swift",
            "Services/GitHubCredentialStore.swift", "Services/GitHubUpdateDownloadStore.swift", "Services/GitHubUpdateNotificationScheduler.swift",
            "Services/GitHubUpdateScanner.swift", "Services/GitHubUpdateService.swift", "Services/IPAImportStore.swift", "Services/LocalVPNService.swift",
            "Services/PairingSetupImporter.swift", "Services/ProgressFileDownload.swift", "Services/SideKickCertificateExport.swift",
            "Services/SideKickDataDirectory.swift", "Services/SideKickLogStorage.swift", "Services/SideKickStorageUsage.swift",
            "Services/SideStoreOperationService.swift", "Services/SigningAccountStore.swift", "Services/SigningExpiry.swift",
            "Services/AppOffloadService.swift", "Services/SideKickDiagnostics.swift",
            "Services/IPAImportDownloadStore.swift", "Services/RefreshFailureReport.swift", "Services/UpdateSuccessRecord.swift",
            "Services/LiveContainerSharedAccess.swift",
            "Services/UpdateSigningIdentityStore.swift", "Services/NativeInstallReplacementReview.swift", "Services/StandaloneCertificateSigning.swift", "Services/GitHubAccountSession.swift", "Services/ManagedStorageFiles.swift"
        ], sources: [
            "Models/GitHubBuildTracking.swift",
            "Models/ImportedIPA.swift",
            "Models/UpdateSigningIdentity.swift",
            "Models/ImportedCertificateCatalog.swift",
            "Models/SideKickTransferIdentifiers.swift",
            "Models/LiveContainerModels.swift",
            "Models/GitHubUpdateConfiguration.swift",
            "Services/GitHubHistoryClient.swift",
            "Services/GitHubHistoryStore.swift",
            "Services/GitHubDiagnosticsStore.swift",
            "Services/DiagnosticsStore.swift",
            "Services/UnsavedSettingsCoordinator.swift",
            "Services/GitHubUpdateDiscovery.swift",
            "Services/AnisetteConfiguration.swift",
            "Services/DailyRefreshReminderPlan.swift",
            "Services/SigningIdentityPolicy.swift",
            "Services/InstallReplacementPolicy.swift",
            "Services/AppInstallationState.swift",
            "Services/CertificateExportPolicy.swift",
            "Services/StorageArchiveImportance.swift",
            "Services/AppIconVariant.swift",
            "Services/RemoteAnisetteConfiguration.swift",
            "Services/AnisetteErrorHint.swift",
            "Services/LiveContainerScanner.swift",
            "Services/LiveContainerStore.swift",
            "Services/LiveContainerSharedStorage.swift",
            "Services/GitHubUpdateConfigurationStore.swift",
            "Services/SideKickStorageCleanup.swift",
            "Services/MachODylibInserter.swift",
            "Services/NowPlayingHandoff.swift"
        ]),
        .testTarget(name: "SideKickCoreTests", dependencies: ["SideKickCore"], path: "Tests/SideKickCoreTests")
    ],
    swiftLanguageModes: [.v5]
)
