# SideStore core reliability pass

**Baseline:** `cc0bd145b00e924d06e941f82529d615e3f35762`. This is a source review with regression checks, not a complete physical-device certification. The known-working Browse V3 changes and nightly bundle identifiers were left in place. No Apple signing, pairing, or entitlement decisions were changed.

| Subsystem | Evidence reviewed | Changes and limits |
| --- | --- | --- |
| Foreground/background lifecycle, intents | AppDelegate/SceneDelegate, AppBootManager, background service modes, refresh intents and BackgroundRefreshAppsOperation | Background refresh now snapshots one preference for both branches and returns synchronous start errors to the extended-task completion. Real background wake, time budgets and network transitions still require real iOS. |
| Source loading and persistence | AppManager, FetchSourceOperation, UpdateKnownSourcesOperation, DatabaseManager and PersistentContainer | A non-2xx HTTP response is rejected before source decoding or writing a feed/known-source cache. V3 source refresh multiplicity/save fixes retained. A real distribution of 100+ feeds, cold launch, upgrades from older Core Data models, disk-full and restoration should be tested. |
| Downloads, installs, updates | AppProtocol, DownloadAppOperation, PipelineRunner/Executor, Operation contexts, CacheAppOperation and InstallAppOperation | Previously the accepted fallback version and fetched URL came from different objects: StoreApp.url means latest available, not latest compatible. Actual selected version now supplies URL, verified OS range and release track. IPA and dependency downloads reject HTTP errors before extraction/copy. No change to signer or verification. Live installation, cancellation during transfers and provision expiry are not proven by fixtures. |
| Storage, export and cache UI | ExportResignedIpaOperation, ClearAppCacheOperation, CacheManager, InstalledApp and FileManager+Backups | Existing exported IPA is not removed before a replacement copy completes. Cleanup no longer mistakes installed resigned IDs or live SideBackup/Temp for orphans, and a failed database fetch cannot authorize backup deletion. The size estimate uses the same identity set on its own Core Data queue. Temp-directory sweeps concurrent with other file operations still need on-device stress. |
| Backup and restore | SideBackup/BackupEngine, PerformBackupRestoreOperation and RemoveBackupDataOperation | A completed first backup is moved into place; a later one replaces the prior directory. Restore semantics, app groups, lock contention, and real-device file-coordination callbacks require integration testing, not changes based on inference. |
| Networking and permissions | LocalNetworkPermissionChecker, BonjourDiscoveryManager, network transfer callbacks, BackgroundAudio/Location service wrappers | Overlapping Local Network checks join one probe. Only the active sender resolves it, and stale timers are ignored. Verified using doubles, not the iOS privacy dialog. Router/APNs/download-start debugging no longer prints raw input URLs or the APNs device token at the touched sites. |
| Notifications | ScheduleExpirationWarningNotificationOperation, AppDelegate notification callbacks, AppManager caller | Uses a valid saved expiration date; replaces future warnings by stable identifier and removes only obsolete ones, rather than deleting all before adding. Scheduling errors are surfaced after attempting remaining milestones. OS delivery timing and denied authorization are device-only. |
| Deep links, launch recovery, widgets and settings | URLHandler/FileImportHandler, MaintenanceManager, WidgetDataManager, widget/intent providers, settings-backed preferences | Router logging redacted. This pass does not claim physical validation of all link handlers, widgets or extensions; broader UI changes belong to the companion UI audit. |
| Build/release and test quality | Product workflow, upstream nightly workflow, staged tree and focused regression script | New macOS CI runs fixtures against extracted production helpers plus source-level wiring checks. Existing release/branch, signing credentials and upstream workflows not replaced. A source check alone is weaker than a hardware test. |

## Running the checks

`python3 scripts/tests/core_reliability/test_core.py` on macOS with Swift runs compiled HTTP, filesystem, and permission-probe regressions. The latter substitutes NetService and application state; it never opens a real network connection or grants permission. `--wiring-only` runs source checks for the actual production call sites. The script prints each test class separately. The product build and on-device tests are separate gates. No fixture tests an Apple account or changes a connected iPhone.

## Scope ledger

937 repository paths were inventoried at the baseline (including folders, asset catalogs, localization, submodule entries, documentation and historical fixtures). That does **not** mean every asset, transitive dependency, platform-specific code path or device was examined. Below are the first-party paths loaded for this core pass; depth varied with evidence. Companion UI/release work has separate coverage.

- `AltStore/AppDelegate.swift`
- `AltStore/Core/Extensions/FileManager+Backups.swift`
- `AltStore/Core/Intents/ViewAppIntentHandler.swift`
- `AltStore/Core/Model/DatabaseManager/DatabaseManager.swift`
- `AltStore/Core/Model/DatabaseManager/PersistentContainer.swift`
- `AltStore/Core/Model/WidgetDataManager+CoreData.swift`
- `AltStore/Extensions/FileManager+DirectorySize.swift`
- `AltStore/Intents/App Intents/AppShortcuts.swift`
- `AltStore/Intents/App Intents/RefreshAllAppsIntent.swift`
- `AltStore/Intents/App Intents/RefreshAllAppsWidgetIntent.swift`
- `AltStore/Intents/Legacy/IntentHandler.swift`
- `AltStore/SceneDelegate.swift`
- `AltWidget/Intents/PaginationIntent.swift`
- `AltWidget/Intents/SelectAppIntent.swift`
- `AltWidget/Intents/WidgetUpdateIntent.swift`
- `AltWidget/Providers/ActiveAppsTimelineProvider+Simulator.swift`
- `AltWidget/Providers/ActiveAppsTimelineProvider.swift`
- `AltWidget/Providers/AppsTimelineProvider.swift`
- `Shared/Extensions/FileManager+SharedDirectories.swift`
- `SideBackup/BackupEngine.swift`
- `SideStore/AppBootManager.swift`
- `SideStore/Core/BackgroundServices/BackgroundAudioService.swift`
- `SideStore/Core/BackgroundServices/BackgroundLocationService.swift`
- `SideStore/Core/BackgroundServices/BackgroundService.swift`
- `SideStore/Core/Bonjour/BonjourDiscoveryManager.swift`
- `SideStore/Core/Bonjour/LocalNetworkPermissionChecker.swift`
- `SideStore/Core/Operations/AppOperation.swift`
- `SideStore/Core/Operations/AsyncOperation.swift`
- `SideStore/Core/Operations/PipelineExecutor.swift`
- `SideStore/Core/Operations/PipelineOperations/CacheAppOperation.swift`
- `SideStore/Core/Operations/PipelineOperations/ExportResignedIpaOperation.swift`
- `SideStore/Core/Operations/PipelineOperations/InstallAppOperation.swift`
- `SideStore/Core/Operations/PipelineOperations/PerformBackupRestoreOperation.swift`
- `SideStore/Core/Operations/PipelineOperations/RemoveBackupDataOperation.swift`
- `SideStore/Core/Operations/PipelineOperations/StageAppOperation.swift`
- `SideStore/Core/Operations/PipelineRunner.swift`
- `SideStore/Core/Operations/RefreshGroup.swift`
- `SideStore/Core/Operations/StandaloneExecutionHandler.swift`
- `SideStore/Core/Operations/StandaloneOperations/BackgroundRefreshAppsOperation.swift`
- `SideStore/Core/Operations/StandaloneOperations/ClearAppCacheOperation.swift`
- `SideStore/Core/Operations/StandaloneOperations/DownloadAppOperation.swift`
- `SideStore/Core/Operations/StandaloneOperations/FetchSourceOperation.swift`
- `SideStore/Core/Operations/StandaloneOperations/ScheduleExpirationWarningNotificationOperation.swift`
- `SideStore/Core/Operations/StandaloneOperations/UpdateKnownSourcesOperation.swift`
- `SideStore/Core/Storage/CacheManager.swift`
- `SideStore/DeepLinks/FileImportHandler.swift`
- `SideStore/DeepLinks/URLHandler.swift`
- `SideStore/MaintenanceManager.swift`
- `SideStore/Widget/WidgetData/WidgetDataManager.swift`
- `SideStore/Widget/WidgetData/WidgetLogManager.swift`
- `SideStore/Widget/WidgetData/WidgetModels.swift`
- `AltStore/Managing Apps/AppManager.swift`
- `AltStore/Core/Protocols/AppProtocol.swift`
- `AltStore/Core/Model/InstalledApp.swift`
- `.github/workflows/nightly.yml`
- `.github/workflows/signforge-verify.yml`

## Second pass: independent whole-tree census and cross-feature contracts

All **412** tracked first-party Swift/ObjC/header files under AltStore (162), AltWidget (17), Shared (16), SideBackup (7), and SideStore (210) were loaded for the second-pass census. Of these 409 are Swift. An automated reader inspected every first-party file for continuation/completion usage, HTTP response handling, storage deletion/replacement, Core Data queue/save usage and timers/cancellation. Candidate matches (not bugs) were found in 26, 23, 10, 28, 57 and 18 files respectively; sets overlap. File inventory/parse can be reproduced with `python3 scripts/tests/core_reliability/sweep.py --parse-swift --manifest first-party-files.txt`. Per-file syntax checks do not resolve cross-target types and do not replace an Xcode build. Coverage excludes dependency internals, historical overlays, generated files and running device services. No exhaustive correctness claim.

Additional traced and fixed:
- **Mobile data restoration on failure:** the batch refresh path previously called its restoration shortcut only after the last successful operation. A thrown install, save or cancellation could leave it skipped. Cleanup now runs once and is awaited before the original error is returned. This does not change how profiles are issued, verified or installed.
- **Widgets/expiration/refresh consistency:** the main app's profile has an explicit key (the effective target ID) in both producer paths. Picking a dictionary's first value could show an extension’s date; the cellular batch path only wrote certificate status and never updated app dates. Both paths now apply the same dates to the app and matching extensions after a successful installation, including custom bundle-ID mapping. No credentials/profiles are added to diagnostics.
- **Older source format:** flattened packages over 2 GiB failed to decode despite the current and legacy persistence fields both supporting 64-bit sizes. The flattened decoder uses the same signed 64-bit type as the current versioned format.
- **Feed/news timestamp precision:** fractional-second ISO timestamps were not parsed as a fractional timestamp. The decoder now supports fractional timezone-bearing timestamps, retains both older formats and uses immutable formatter configurations per decoding pass.

## Still requires physical or service-level testing

- On-device background execution and system privacy prompts; repeated install/update/deactivate cycles with real network interruption, storage pressure, and removal of an app during refresh.
- Confirm cellular shortcut restoration on an actual phone when a real install/save fails; confirm the dates shown for an app and its extensions on a device with valid profiles. The automated tests only inject ordinary errors and synthetic metadata, not profiles or credentials.
- Core Data upgrades from each historical model using copies of real stores; entitlement-specific app-group and device backup/restore behavior; tvOS and widget timelines in their actual processes.
- Complete unsigned app compilation and installed bundle/extension identity checks are integrated separately. No generated test credential or physical-device claim is implied.

The full machine-readable source inventory is produced by the audit workflow; the paths listed above identify deeper manual tracing and should not be read as the boundaries of the census.

### Source refresh caller reconciliation

The catalog writer commits once (including successful feeds when others fail) and rolls back on an actual save failure. The aggregate UI consumer now preserves that outcome and makes no second save attempt. Database failure fetching the initial source list is distinguished from an empty list.

The background notification reader previously queried the “old” catalog after the writer had already committed the new one. It now snapshots update/build pairs and source-scoped news IDs on its own background context **before** starting fetch; post-commit decisions use this baseline and skip notifications if the snapshot could not be obtained. This also fixes repeated update alerts caused by discarding the old nonempty build string. On mixed feed outcomes, already committed changes can produce notifications while the caller still receives the aggregate error. OS notification delivery remains an on-device validation item.
