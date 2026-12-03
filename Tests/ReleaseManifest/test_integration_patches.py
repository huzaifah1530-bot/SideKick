"""Check the CI patch sequence against the pinned vendor revision, without editing it."""
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
PATCHES = [
    "sidestore-sidekick.patch",
    "sidestore-certificate-error-classification.patch",
    "sidestore-use-account-certificate-for-refresh.patch",
    "sidestore-compiler-workarounds.patch",
    "sidestore-view-body-compile.patch",
]


class IntegrationPatchTests(unittest.TestCase):
    def test_ci_patch_sequence_and_integrated_bootstrap(self):
        with tempfile.TemporaryDirectory(prefix="sidekick-patch-check-") as directory:
            checkout = Path(directory)
            subprocess.run(["git", "init", "--quiet", str(checkout)], check=True)
            paths = set()
            audit_patch = (ROOT / "patches/sidestore-audit-fixes.patch").read_text(encoding="utf-8")
            paths.update(path.rstrip("\t\r") for path in re.findall(r"^--- a/(.+)$", audit_patch, re.M))
            paths.update([
                "SideStore/Core/DeviceApi/MinimuxerWrapper.swift",
                "AltStore/Core/Model/Team.swift", "SideStore/Core/Auth/AuthManager.swift",
                "SideStore/Core/Operations/PipelineRunner.swift",
                "SideStore/Core/Operations/PipelineOperations/UpdateAppCertificateOperation.swift",
                "SideStore/Core/Operations/PipelineOperations/VerifyCertificateOperation.swift",
                "SideBackup/SideBackupApp.swift", "SideStore/Core/Operations/PipelineOperations/StageBackupAppOperation.swift",
                "SideBackup/ContentView.swift", "SideBackup/ConsoleLog.swift",
                "Shared/Extensions/Bundle+AltStore.swift", "SideStore/Core/Operations/PipelineExecutor.swift",
                "SideStore/Core/Operations/PipelineOperations/FetchProvisioningProfilesOperation.swift",
                "SideStore/Core/Operations/PipelineOperations/ResignAppOperation.swift",
                "SideStore/Core/Operations/PipelineOperations/PrepareAppExtensionBundleIDsOperation.swift",
                "SideStore/Core/Operations/PipelineOperations/RemoveBackupDataOperation.swift",
                "AltWidget/Info.plist", "SideBackup/Info.plist",
                "AltStore/Resources/ReleaseEntitlements.plist",
                "AltStore/AltStoreFree.entitlements",
                "SideStore/MaintenanceManager.swift", "SideStore/Utils/iostreams/ConsoleLog.swift",
                "SideStore/Utils/common/FileOutputStream.swift",
                "SideStore/Core/Anisette/AnisetteProvider.swift",
                "SideStore/Core/Anisette/OnDeviceAnisetteManager.swift",
                "SideStore/Core/Operations/StandaloneOperations/SignInOperation.swift",
                "SideStore/Core/Operations/PipelineOperations/InstallAppOperation.swift",
                "SideStore/DeepLinks/URLHandler.swift",
            ])
            for patch in PATCHES:
                content = (ROOT / "patches" / patch).read_text(encoding="utf-8")
                paths.update(path.rstrip("\t\r") for path in re.findall(r"^--- a/(.+)$", content, re.M))
                # macOS CI checks out LF; Windows core.autocrlf may give us CRLF.
                (checkout / patch).write_bytes(content.encode("utf-8"))
            for path in paths:
                content = subprocess.check_output([
                    "git", "-C", str(ROOT / "Vendor/SideStore"), "show", "HEAD:" + path,
                ])
                target = checkout / path
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(content)
            for path in ["DeviceGateway/DeviceGatewayAPI.swift", "DeviceGateway/idevice/IdeviceGateway.swift",
                         "DeviceGateway/libimobiledevice/LibimobiledeviceGateway.swift"]:
                content = subprocess.check_output(["git", "-C", str(ROOT / "Vendor/SideStore/Dependencies/minimuxer"), "show", "HEAD:" + path])
                target = checkout / "Dependencies/minimuxer" / path
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(content)
            for patch in PATCHES:
                command = ["git", "-C", str(checkout), "apply"]
                if patch in PATCHES[1:3]:
                    command.append("--unidiff-zero")
                result = subprocess.run(command + [str(checkout / patch)], capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, f"{patch}: {result.stderr}")

            import sys
            result = subprocess.run([sys.executable, str(ROOT / "scripts/integrate-sidekick.py"), str(checkout)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            patch_path = checkout / "audit.patch"
            patch_path.write_bytes(audit_patch.encode("utf-8"))
            result = subprocess.run(["git", "-C", str(checkout), "apply", str(patch_path)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            for name in ("sidestore-anisette-recovery.patch", "sidestore-diagnostics.patch"):
                patch_path.write_bytes((ROOT / "patches" / name).read_text(encoding="utf-8").encode("utf-8"))
                result = subprocess.run(["git", "-C", str(checkout), "apply", str(patch_path)], capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, f"{name}: {result.stderr}")
            if compiler := shutil.which("swiftc"):
                for relative in ("SideStore/Core/Anisette/AnisetteProvider.swift", "SideStore/Core/Operations/StandaloneOperations/SignInOperation.swift"):
                    subprocess.run([compiler, "-frontend", "-parse", str(checkout / relative)], check=True)
            result = subprocess.run([sys.executable, str(ROOT / "scripts/integrate-backup-helper.py"), str(checkout)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            patch_path.write_bytes((ROOT / 'patches/sidestore-signing-repairs.patch').read_text(encoding='utf-8').encode('utf-8'))
            result = subprocess.run(['git', '-C', str(checkout), 'apply', str(patch_path)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            result = subprocess.run([sys.executable, str(ROOT / "scripts/integrate-standalone-certificates.py"), str(checkout)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            verify = (checkout / "SideStore/Core/Operations/PipelineOperations/VerifyCertificateOperation.swift").read_text()
            standalone = verify[verify.index('if let identity = await StandaloneCertificateSigning.current'):verify.index('let team = try await AuthManager.shared.getAuthenticatedTeam()')]
            self.assertIn('self.ocspCheck(certificate)', standalone)
            self.assertNotIn('DeveloperPortalProxy', standalone)
            self.assertIn('return', standalone)
            team_source = (checkout / "AltStore/Core/Model/Team.swift").read_text()
            accountless = team_source[team_source.index('public init(certificateTeam:'):team_source.index('public init(_ team:')]
            self.assertNotIn('self.account =', accountless)
            if compiler := shutil.which("swiftc"):
                for relative in ["AltStore/Core/Model/Team.swift", "SideStore/Core/Auth/AuthManager.swift",
                    "SideStore/Core/Operations/PipelineRunner.swift",
                    "SideStore/Core/Operations/PipelineOperations/UpdateAppCertificateOperation.swift",
                    "SideStore/Core/Operations/PipelineOperations/VerifyCertificateOperation.swift"]:
                    subprocess.run([compiler, "-frontend", "-parse", str(checkout / relative)], check=True)
            result = subprocess.run([sys.executable, str(ROOT / "scripts/integrate-install-review.py"), str(checkout)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            installation = (checkout / 'SideStore/Core/Operations/PipelineOperations/InstallAppOperation.swift').read_text()
            execute = installation[installation.index('override func execute'):installation.index('private func removeRefreshedIPA')]
            self.assertLess(execute.index('NativeInstallReplacementReview.review'), execute.index('let installedApp = try await installApp'))
            self.assertIn('finalIdentifier: resignedAppBundle.bundleIdentifier', execute)
            result = subprocess.run([sys.executable, str(ROOT / "scripts/integrate-app-settings.py"), str(checkout)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            links = (checkout / "SideStore/DeepLinks/URLHandler.swift").read_text(encoding="utf-8")
            self.assertLess(links.index("SideKickIncomingIPA.handle(url)"), links.index("SideKickForeignLink.handle(url)"))
            self.assertLess(links.index("SideKickForeignLink.handle(url)"), links.index("if url.isFileURL"))
            self.assertLess(links.index('SideKickLinkLog.record("Received'), links.index("SideKickShareLink.handle(url)"))
            scene = (checkout / "AltStore/SceneDelegate.swift").read_text(encoding="utf-8")
            self.assertIn('func scene(_ scene: UIScene, continue userActivity: NSUserActivity)', scene)
            self.assertIn('SideKickLinkLog.recordActivities(connectionOptions.userActivities, source: "Launch")', scene)
            resign = (checkout / "SideStore/Core/Operations/PipelineOperations/ResignAppOperation.swift").read_text(encoding="utf-8")
            self.assertLess(resign.index("SideKickAppSettings.applySigningOverrides("),
                            resign.index("try InfoPlistParser(dictionary: infoDictionary).write(to: appBundle.infoPlistURL)"))
            contexts = (checkout / "SideStore/Core/Operations/OperationContexts.swift").read_text(encoding="utf-8")
            self.assertIn("var sideKickSignedSettings: [String: Bool] = [:]", contexts)
            self.assertIn("var sideKickSignedNowPlaying: [String: Bool] = [:]", contexts)
            self.assertIn("var sideKickSignedRedirectNowPlaying: [String: Bool] = [:]", contexts)
            # Both Now Playing libraries are attached on the staged bundle before signing.
            self.assertLess(resign.index("SideKickTweakInjector.applyNowPlayingSetting("),
                            resign.index("        return appBundleURL"))
            self.assertLess(resign.index("SideKickTweakInjector.applyNowPlayingReporter("),
                            resign.index("        return appBundleURL"))
            cache = (checkout / "SideStore/Core/Operations/PipelineOperations/CacheResignedMetadataOperation.swift").read_text(encoding="utf-8")
            # Recorded before the self-update skip, so SideKick's own setting is tracked too.
            self.assertLess(cache.index("SideKickAppSettings.recordSigned(self.context.sideKickSignedSettings)"),
                            cache.index("if resignedID.isAltStoreAppID"))
            self.assertIn("SideKickAppSettings.recordSignedNowPlaying(self.context.sideKickSignedNowPlaying)", cache)
            self.assertIn("SideKickAppSettings.recordSignedRedirectNowPlaying(self.context.sideKickSignedRedirectNowPlaying)", cache)
            if compiler := shutil.which("swiftc"):
                from install_review_checks import verify_lookup
                verify_lookup(checkout, compiler)
                for relative in ["SideStore/Core/DeviceApi/MinimuxerWrapper.swift",
                    "Dependencies/minimuxer/DeviceGateway/DeviceGatewayAPI.swift",
                    "Dependencies/minimuxer/DeviceGateway/idevice/IdeviceGateway.swift",
                    "Dependencies/minimuxer/DeviceGateway/libimobiledevice/LibimobiledeviceGateway.swift"]:
                    subprocess.run([compiler, "-frontend", "-parse", str(checkout / relative)], check=True)


            atomic = installation[installation.index('        let isBackupHelper ='):installation.index('        let (installedApp, isDifferentSideStore, bundleID, isSelfReinstall, isSideBackup)')]
            self.assertLess(atomic.index('try await installIPA'), atomic.index('self.fetchOrCreateApp'))
            self.assertIn('installed.isActive = true', atomic)
            self.assertLess(atomic.index('try await installIPA'), atomic.index('AppInstallationState.recordSuccessfulInstall'))
            self.assertLess(atomic.index('installed.isActive = true'), atomic.index('AppInstallationState.recordSuccessfulInstall'))
            stage = (checkout / "SideStore/Core/Operations/PipelineOperations/StageBackupAppOperation.swift").read_text()
            self.assertIn('updates["SideKickBackupAppGroup"] = backupGroup', stage)
            shared = (checkout / "Shared/Extensions/Bundle+AltStore.swift").read_text()
            self.assertIn('return self.appGroups.contains(expected) ? expected : nil', shared)
            provisioning = (checkout / "SideStore/Core/Operations/PipelineOperations/FetchProvisioningProfilesOperation.swift").read_text()
            self.assertIn('targetAppBundle.infoPlist["SideKickBackupAppGroup"] as? String == groupIdentifier', provisioning)
            self.assertIn('Bundle.main.appGroups.contains(groupIdentifier)', provisioning)
            self.assertLess(provisioning.index('return groupIdentifier'), provisioning.index('return groupIdentifier + "." + team.identifier'))
            signing = (checkout / "SideStore/Core/Operations/PipelineOperations/ResignAppOperation.swift").read_text()
            self.assertIn('appexBundleIds[appBundle.bundleIdentifier]', signing)
            self.assertIn('try self.validateExtensionIdentifiers(in: preparedApp)', signing)
            self.assertIn('requiredAppGroups: requiredAppGroups', signing)
            self.assertIn('requestedEntitlements(for: targetAppBundle, team: team)', provisioning)
            self.assertIn('groupIdentifier == Bundle.main.altstoreAppGroup', provisioning)
            self.assertIn('appbundleIdentifier = Bundle.activeBundle.bundleIdentifier', shared)
            self.assertIn('baseAltStoreAppGroupID = "group.com.sidekick.app"', shared)
            self.assertIn('self == "com.sidekick.app"', shared)
            self.assertIn('resignedAppBundle.infoPlist["CFBundleExecutable"] as? String == "SideBackup"', signing)
            # Bundle(url:) is cached per path; restore re-stages the original app at the helper's App.app.
            self.assertNotIn('executableName == "SideBackup"', signing)
            self.assertIn(').contains(expected)', signing)
            # Apple-account re-signs must keep the backup group; imported certificates are
            # exempt because SideKick warns before that re-sign.
            guard = 'if resignedAppBundle.isAltStoreApp, self.context.overrideSigningCertificate == nil {'
            self.assertIn(guard, signing)
            self.assertIn('existingGroup.map({ groups.contains($0) }) ?? true', signing)
            self.assertLess(signing.index(guard), signing.index('return resignedAppBundle'))
            self.assertIn('com.apple.security.application-groups', (checkout / 'AltStore/AltStoreFree.entitlements').read_text())
            helper = (checkout / "SideBackup/ContentView.swift").read_text()
            self.assertNotIn('Color("Background")', helper)
            self.assertIn('Activity Log', helper)
            self.assertIn('SideKick', helper)
            if compiler := shutil.which("swiftc"):
                from signing_repair_checks import verify_repairs
                verify_repairs(checkout, compiler)
                for relative in ["SideBackup/ContentView.swift", "Shared/Extensions/Bundle+AltStore.swift",
                                 "SideStore/Core/Operations/PipelineExecutor.swift",
                                 "SideStore/Core/Operations/PipelineOperations/StageBackupAppOperation.swift",
                                 "SideStore/Core/Operations/PipelineOperations/FetchProvisioningProfilesOperation.swift",
                                 "SideStore/Core/Operations/PipelineOperations/ResignAppOperation.swift",
                                 "SideStore/Core/Operations/PipelineOperations/PrepareAppExtensionBundleIDsOperation.swift",
                                 "AltStore/Managing Apps/AppManager.swift"]:
                    subprocess.run([compiler, "-frontend", "-parse", str(checkout / relative)], check=True)
                # Exercise the actual composed resolver with different host/helper IDs.
                getter = re.search(r'@objc dynamic var altstoreAppGroup: String\? \{.*?\n    \}', shared, re.S).group(0)
                fixture = '''import Foundation
enum Bundle {
    static let baseAltStoreAppGroupID = "group.com.spotify.client.TEAM"
    enum Info {
        static let activeBundleIdentifier = "com.sidekick.app.TEAM"
        static let appbundleIdentifier = activeBundleIdentifier
    }
}
struct FakeBundle {
    let appGroups: [String]
    let expected: String?
    func object(forInfoDictionaryKey: String) -> Any? { expected }
    GETTER
}
let host = "group.com.sidekick.app.TEAM"
precondition(FakeBundle(appGroups: [host], expected: host).altstoreAppGroup == host)
precondition(FakeBundle(appGroups: [host + ".TEAM"], expected: host).altstoreAppGroup == nil)
precondition(FakeBundle(appGroups: [Bundle.baseAltStoreAppGroupID], expected: host).altstoreAppGroup == nil)
precondition(FakeBundle(appGroups: [Bundle.baseAltStoreAppGroupID], expected: nil).altstoreAppGroup == Bundle.baseAltStoreAppGroupID)
'''.replace('GETTER', getter.replace('@objc dynamic ', ''))
                identity_getter = re.search(r'    var isAltStoreAppID: Bool \{.*?^    \}', shared, re.S | re.M).group(0)
                fixture += '\nextension String {\n' + identity_getter + '\n}\n'
                fixture += '''precondition("com.sidekick.app".isAltStoreAppID)
precondition("com.sidekick.app.TEAM".isAltStoreAppID)
precondition(!"com.sidekick.app.Widget".isAltStoreAppID)
precondition(!"other.com.sidekick.app.TEAM".isAltStoreAppID)
'''
                source = checkout / "BackupGroupFixture.swift"
                source.write_text(fixture)
                binary = checkout / "backup-group-fixture"
                subprocess.run([compiler, str(source), "-o", str(binary)], check=True)
                subprocess.run([str(binary)], check=True)
                # Run the actual pre-install self-update guard against signed grants.
                guard = re.search(r'        if resignedAppBundle.isAltStoreApp, self.context.overrideSigningCertificate == nil \{.*?^        \}', signing, re.S | re.M).group(0)
                source.write_text('''import Foundation
enum Entitlement: Hashable { case appGroups }
struct Host { let altstoreAppGroup: String? }
enum Bundle {
    static let baseAltStoreAppGroupID = "group.com.sidekick.app.TEAM"
    static var main = Host(altstoreAppGroup: nil)
}
enum OperationError: Error { case invalidParameters(String) }
struct SignedApp {
    let isAltStoreApp: Bool
    let entitlements: [Entitlement: Any]
}
struct Context { var overrideSigningCertificate: Int? = nil }
struct Validator {
    var context = Context()
    func validate(_ resignedAppBundle: SignedApp) throws {
    GUARD
    }
}
func accepts(_ groups: [String], isStore: Bool = true, imported: Bool = false) -> Bool {
    do {
        try Validator(context: Context(overrideSigningCertificate: imported ? 1 : nil))
            .validate(SignedApp(isAltStoreApp: isStore, entitlements: [.appGroups: groups]))
        return true
    } catch { return false }
}
let group = Bundle.baseAltStoreAppGroupID
precondition(accepts([group])) // repair a store that currently has no group
precondition(!accepts([]))
precondition(accepts([], imported: true)) // warned imported-certificate re-sign
precondition(!accepts(["group.some.other.app"]))
Bundle.main = Host(altstoreAppGroup: group + ".existing")
precondition(!accepts([group])) // never orphan existing backups
precondition(accepts([group, group + ".existing"]))
precondition(accepts([], isStore: false)) // unrelated apps need no store group
'''.replace('GUARD', guard))
                subprocess.run([compiler, str(source), "-o", str(binary)], check=True)
                subprocess.run([str(binary)], check=True)
            for relative, patch_name in [
                ("Dependencies/SideSign", "sidesign-audit-fixes.patch"),
                ("Dependencies/minimuxer", "minimuxer-audit-fixes.patch"),
            ]:
                dependency = checkout / relative
                dependency.mkdir(parents=True, exist_ok=True)
                subprocess.run(["git", "init", "--quiet", str(dependency)], check=True)
                content = (ROOT / "patches" / patch_name).read_text(encoding="utf-8")
                paths = re.findall(r"^--- a/(.+)$", content, re.M)
                for path in paths:
                    path = path.rstrip("\t\r")
                    target = dependency / path
                    target.parent.mkdir(parents=True, exist_ok=True)
                    target.write_bytes(subprocess.check_output(["git", "-C", str(ROOT / "Vendor/SideStore" / relative), "show", "HEAD:" + path]))
                patch_path.write_bytes(content.encode("utf-8"))
                result = subprocess.run(["git", "-C", str(dependency), "apply", str(patch_path)], capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                if relative == 'Dependencies/SideSign':
                    signing_path = 'Sources/CodeSigning/CodeSignerAPI.swift'
                    target = dependency / signing_path
                    target.parent.mkdir(parents=True, exist_ok=True)
                    target.write_bytes(subprocess.check_output(['git', '-C', str(ROOT / 'Vendor/SideStore' / relative), 'show', 'HEAD:' + signing_path]))
                    patch_path.write_bytes((ROOT / 'patches/sidesign-required-app-groups.patch').read_text(encoding='utf-8').encode('utf-8'))
                    result = subprocess.run(['git', '-C', str(dependency), 'apply', str(patch_path)], capture_output=True, text=True)
                    self.assertEqual(result.returncode, 0, result.stderr)
            delegate = (checkout / "AltStore/AppDelegate.swift").read_text(encoding="utf-8")
            begin = delegate.index("private func prepareForBackgroundFetch()")
            end = delegate.index("\n    }", begin)
            self.assertNotIn("requestAuthorization", delegate[begin:end])
            self.assertIn("GitHubUpdateNotificationRouteStore.recordTap", delegate)
            self.assertIn("try SideKickDataDirectory.prepareBeforeDatabaseStart()", delegate)
            self.assertIn("MARKETING_VERSION = 0.11.0", (checkout / "Build.xcconfig").read_text(encoding="utf-8"))
            project = (checkout / "AltStore.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
            self.assertIn("App/SideKickApp.swift,", project)
            self.assertIn("path = ../../SideKick;", project)


if __name__ == "__main__":
    unittest.main()
