# Ported settings functionality

This audit follows each SideKick control to the pinned SideStore implementation. These are code-level connections; signing, networking, permissions, background execution, and file migration still require physical-device validation.

| Control | Runtime connection and behavior |
| --- | --- |
| Automatic app refresh | `isBackgroundRefreshEnabled` gates `AppDelegate.performBackgroundFetch`. The bootstrap and toggle set the minimum background-fetch interval. iOS chooses when to run it; it does not check GitHub. |
| Keep SideKick active during refresh | `PipelineRunner.perform` reads `isIdleTimeoutDisableEnabled`, disables the screen idle timer during operations, and restores it afterward. |
| Refresh over cellular | `CellularRefreshManager` reads `isCellularRefreshEnabled`. Send/refresh operations invoke the configured data-off/data-on shortcuts around the device connection. The new shortcut page edits the names the manager consumes. A VPN and correctly configured shortcuts are still required. |
| Keep-alive enabled and method | Calls `BackgroundServiceManager.setEnabled` and `switchTo`. Changing the method explicitly stops the prior service before starting the new one. Location uses iOS location permission; the page shows a Settings link when access is denied. |
| Confirm before installing | `InstallConsoleView` reads `isInstallConfirmationEnabled` before SideKick's own install/update begins. SideStore's deep-link install dialog also reads it. |
| Open app after installation | `AppManager.install` checks `isAutoLaunchAppAfterInstallEnabled` after successful installation and opens the installed app's URL. It excludes SideKick itself. |
| Clear customizations after uninstall | `CacheResignedMetadataOperation.clearCustomizations` reads `isClearCustomizationsOnUninstallEnabled` in the removal pipeline. Removing an imported IPA is not an uninstall and does not invoke this option. |
| Prefer the resigned IPA | `CreateIpaOperation`, `SendAppOperation`, and `InstallAppOperation` read `preferResignedIPA` to choose IPA or bundle installation. |
| Save resigned apps | `ExportResignedIpaOperation` reads `isExportResignedAppEnabled` and saves a copy in Documents/ResignedApps, replacing the same app's existing export. These user-requested copies are counted in Storage and kept by cleanup. |
| Disable app limit | `InstalledApp` and `AppManager` read `isAppLimitDisabled`; the setting is disabled when the pinned engine reports neither MacDirtyCow nor sparseRestore support. It cannot bypass Apple limits on unsupported iOS versions. |
| Local Connection | `LocalVPNService` checks whether LocalDevVPN's 10.7.x tunnel is up and acquires/releases a shared operation connection that verifies the paired iPhone. SideKick ships no VPN extension. |
| Pairing-port retry | Minimuxer port discovery reads `isAutoRetryRemotePairingPortEnabled`. |
| Remote pairing port | Updates `remotePairingPortOverride` and synchronizes the live Minimuxer backend. |
| Local addresses | LocalDevVPN uses its fixed IPv4 peer/interface. An IPv6 input-acceptance toggle is not shown because this page no longer exposes a custom address editor. |
| Import pairing file | `PairingSetupImporter` imports the trust record, `AppBootManager` restarts Minimuxer, and a live UDID probe updates the verified setup state. |
| On-device Anisette | `AnisetteProvider.fetch` reads `useOnDeviceAnisette` for the next authentication request. |
| Servers & Server Lists | Uses `AnisetteServersView`, which edits `AnisetteServersManager`'s catalogue, selects servers, syncs a remote source, and imports saved lists. Remote authentication consumes this catalogue. The prior standalone URL fields and unused authentication Offline mode toggle were removed. Catalogue file/offline mode is handled by the working server manager page. |
| Storage | Lists imported copies and actual signing/temporary/export directories. Cleanup removes unused payloads, orphaned downloaded IPA copies, and abandoned staging files; it keeps installed records, current signing sources, and exported IPAs. |
| GitHub tokens | Named tokens are validated and kept in Keychain. Each app can select a default token and each GitHub download can override it. GitHub repository, Contents, and Actions permissions still determine access. |

The integration patch also cleans pipeline staging in a `defer` so an error or cancellation does not bypass the success-only cleanup step. Owned staging directories record their process ID, allowing startup cleanup to distinguish abandoned work from operations in the current process.


## Update checks, account recovery and storage

The daily refresh App Intent and native background refresh callback both call `GitHubUpdateScanner`. It uses each app's selected token and update baseline, then posts notifications for newly detected builds. The shortcut scans before daily refresh deduplication and before attempting the local tunnel. Background execution remains subject to iOS; notification permission is required. Notification history prevents duplicate alerts for the same build after dismissal.

`SigningAccountStore` stores non-secret account/team metadata in the private `SigningAccounts.json` catalogue and keeps all session secrets in its existing Keychain vault. Known missing Core Data account/team records can be recovered; explicitly removed accounts stay removed. A failed read retains the last list, exposes retry, and offers sign-in recovery. Setup completion is persisted so a missing session later directs users to Accounts instead of treating every update as a first install. Different signing teams or app containers cannot inherit protected Keychain secrets.

Storage now counts the complete app container and any accessible App Group, including hidden files, allocated file sizes, database WALs, logs, caches and all temporary files. Folder pages expose the breakdown. Diagnostic output is capped at 5 MiB per active log and 10 MiB of retained older logs. Cleanup clears URL cache responses and retains the existing conservative orphan/pipeline pruning. iOS Storage accounting may differ or update later; device measurements are still needed to identify any remaining large directories.


## Free-account connection compatibility

The local connection always uses the LocalDevVPN app. Setup, install, refresh, re-sign, JIT and scheduled refresh all use the same connection service, which verifies the paired device before starting Minimuxer. SideKick never controls or stops LocalDevVPN's tunnel.

CI packages `SideKick-unsigned.ipa` without a VPN extension or host VPN entitlement requests. The built-in VPN variant was removed; the local connection always uses LocalDevVPN. No paid-account requirement is imposed on ordinary SideKick installs or refreshes.
# LiveContainer and storage additions

My Apps → LiveContainer opens the connection manager. Link an actual Applications directory exposed by Files; connections retain bookmarks and support rescan/reconnect/disconnect/forget. Shared App Group access is conditional on a provider exposing it. Guest source settings reuse GitHub tokens/history and participate in normal foreground/background/shortcut update checks, while guest installations remain outside the signing pipeline.

Settings → Storage supports explicit file and folder deletion throughout SideKick's editable storage. Old downloads and unused sources delete without a warning. Current signing sources, matching installed-version/build IPAs, backups and saved records require confirmation. Deletion rechecks the current references and waits for signing, downloads and IPA preparation to finish. Imported IPA deletions also update their library entries. Live databases (including sidecars) and settings/catalogue files are queued for the next launch; database deletion resets its entire file family before Core Data opens it. Symbolic links are not followed. Automatic cleanup remains conservative and separate from explicit deletion.

## Daily refresh reminders and certificate recovery

App Refresh includes daily reminder notifications and a chosen shortcut time. The user sets the Shortcuts automation to the same time. SideKick queues up to 28 days of reminders for ten minutes after that time, limited by the remaining notification budget, and replenishes them on launch and shortcut runs. A complete successful refresh acknowledges the current day and moves the next reminder to tomorrow. Failures and missed shortcut runs do not acknowledge it. This replaces the previous two-day expiry warning and four-day failure threshold.

Ordinary app installation writes its new identity and active status only after iOS accepts the replacement. Re-signing cannot silently switch the installed app's real signing team. Recovery of a false inactive record can reinstall its retained binary without the shared backup helper; genuine offloads keep their backups protected and require the original shared-storage permissions. The offloaded app detail page's three-dot menu can remove the saved row without deleting recovery files; Storage is where users deliberately remove those files.

Signing expands wildcard application identifiers using the profile's original App ID prefix. Explicit profiles retain their supplied signing entitlement for compatibility with certificate providers that supply a single App ID.

Refresh/re-sign/update account options show all saved sessions. Same-team accounts operate on the current app; another team offers a separate IPA-based installation review. Installed GitHub build selection preserves manual changes and retains exact historical keys. See [integration documentation](livecontainer-integration.md) for supported limits and device validation.

## Independent imported certificates

Accounts has separate Apple Accounts and Certificates sections. Imported .p12/profile pairs are selected directly for installs and re-signs; they do not require an Apple sign-in or create an Apple Account record. The profile supplies the signing Team ID. Updates and refreshes find the imported identity by the certificate serial recorded on the installed app. Legacy account assignments are retained for catalog compatibility but Apple-account signing defaults to Apple's certificate.

Explicit (single-App-ID) profiles retain their supplied signing entitlement without an additional bundle-ID restriction. Wildcard profiles expand to the app bundle ID using the profile's original App ID prefix. Re-signing an existing app still requires the same actual signing team.

SideKick itself is the exception: a SideKick copy whose bundle ID differs from its signed application-identifier can't receive files from the document picker. Re-sign → SideKick with a certificate from another team (or an explicit profile for a different App ID) installs a separate copy under the profile's App ID (`com.sidekick.app.<team>` for wildcard profiles). Installing a downloaded SideKick IPA with an explicit-profile certificate uses the profile's App ID too.

Other apps signed with an explicit profile claim that profile's App ID, so iOS sends their Live Activity and Dynamic Island taps to whichever app owns it (often SideKick). SideKick forwards any incoming link whose scheme it doesn't own, such as `spotify:`, back to iOS so the right app opens. Taps without a link, like the lock-screen Now Playing card, can't be forwarded.

Each app's Details page shows its version with the build in brackets and per-app settings. Block Live Activities removes `NSSupportsLiveActivities` and `NSSupportsLiveActivitiesFrequentUpdates` when SideKick signs the app (install, update or re-sign; refresh doesn't re-sign). The original values are kept and restored when the setting is turned off. The value is recorded as applied only after the signed app installs; until then the app page and Details page show a re-sign banner, and changing the toggle offers to re-sign.

Hide from Now Playing removes an app from the lock screen and Dynamic Island media player while keeping playback working. iOS shows that player for any app reporting what it plays, independent of Live Activities, so blocking Live Activities does not remove it. SideKick attaches a small library (`SuppressNowPlaying.dylib`) to the app when signing it, which stops the app publishing Now Playing metadata; its in-app controls still work, but system media controls (lock screen, Control Center, headphone buttons) go away for that app. The library is a Mach-O that SideKick's injector adds via an `LC_LOAD_DYLIB` command written into existing load-command padding, so the executable never grows and fat-slice offsets stay valid; if there is no room it signs without the library rather than corrupting the binary. Each sign first strips any previous copy, so turning the setting off never leaves a dangling load command. Applies on install, update or re-sign, like the Live Activity setting.

Reopen This App from SideKick handles the case where a Now Playing tap opens SideKick instead of the app (because the app is signed under another app's single App ID). iOS gives SideKick no information about that tap, and the private Now Playing API needs an entitlement a certificate profile can't grant. Instead, SideKick injects a reporter library (`ReportNowPlaying.dylib`) that, each time the app reports what it plays, writes a note (the app's bundle id, a URL scheme, and the time) to the shared keychain. Apps signed with the same single-App-ID certificate share a default keychain group, so the matching SideKick copy reads the latest note when it opens and offers to reopen the app. With Settings → Advanced → Auto-open the playing app on, it opens after a short countdown you can cancel; otherwise it shows an Open button. This only works for apps signed with the same certificate as the SideKick copy that opens, is mutually exclusive with Hide from Now Playing, and applies on re-sign. Needs device testing. Settings → Diagnostics → Incoming Links lists the scheme and host of each link or user activity iOS delivered and whether forwarding succeeded. Forwarding waits until SideKick is active, because iOS can ignore open requests during launch.

First installs have a Bundle ID box on the signing-identity screen. Empty keeps the default; a menu fills in a single-App-ID certificate's App ID, which makes that app's lock screen and Live Activity taps open it. Updates keep the installed ID. Details → Change Bundle ID reinstalls an installed app from its original IPA under a new ID with the same signing identity; iOS treats it as a separate app, so the old copy and its data stay until deleted. If the new ID belongs to an installed app, the replacement review asks before replacing it.

Accounts → + → Certificate opens certificate import and management. The Certificates section lists imported identities without an extra management row.

After iOS accepts an ordinary native install, SideKick clears recovery/hidden-entry markers for that installed bundle ID, independently of SideKick's own signing certificate. Transfer metadata is marked active without deleting its exported files. Existing markers from an older build are repaired by a successful reinstall; flags alone are not proof that an interrupted restore completed.

LiveContainer certificate export reads its recorded signer and cached signing certificate, rather than an account's former imported-certificate assignment. It supports imported identities without an Apple login, verifies the exported identity matches the installed signer, and checks revocation before returning the callback. A rotated/missing certificate requires re-signing LiveContainer; export does not create or revoke certificates.

## Matching IPA import review and replacement confirmation

File, URL and repository imports that match saved installations open an Imported Package page with the package icon, version, build and bundle ID. Users can queue an update for a selected installation, keep the package as a separate import, or cancel. Back/cancel discards only the unsaved prepared package; choosing a separate app saves an ordinary import and leaves signing to the usual installation flow. Multiple file imports pause until the choice is saved or cancelled.

New package installation checks the final signed bundle ID against the paired device immediately before native installation. This includes apps installed outside SideKick, custom bundle IDs, another certificate on the same team, and SideKick itself. A real collision asks for replacement confirmation. A unique bundle ID proceeds without that warning. A deliberately queued update already authorizes replacing its selected target; customization that instead targets another installed app still requires confirmation. Cancelling retains the saved imported IPA and leaves the native installation unchanged. Device lookup failures stop the installation instead of assuming the ID is unused.

The read-only query uses installation_proxy Lookup/get_apps on the existing paired-device connection. ABI references: [libimobiledevice Lookup](https://github.com/libimobiledevice/libimobiledevice/blob/master/src/installation_proxy.c) and [the pinned IDevice FFI](https://github.com/SideStore/idevice/blob/3e55c84/ffi/src/installation_proxy.rs). The latter takes an optional application-type C string and owns both a plist array and its outer allocation; the integration uses its matching release functions, including for empty results.
