# V4 integration: queued imports and coordinated cache/deletion

Base: `f9fa03404e043d80d25807e4a18336de2c5d333f`.

## Reviewed interactions

- AppDelegate/FileImportHandler/MyApps cold import submission, serialized staging, invisible pending queue, confirmation and final cleanup.
- Clear Cache enumeration and display size, currently active install/refresh status, backup storage identities and explicit backup deletion.
- Database startup gate, persistent-store callback aggregation, source ingestion ownership, refresh/update main/extension dates, foreground/background completion, notification baselines, and compiled core changes. Background-refresh context/extension races are under a separate extension audit; no signing or pairing behavior is changed here.

## Confirmed defects

1. V4 introduces temporary directories prefixed `SideStore-import-<UUID>`. A queued import can be still actively owned before it has an AppManager operation, and the previous Clear Cache sweep removed it. The cache size display also counted those bytes as reclaimable. Staging has a shared directory ownership classifier; both cleanup and accounting exclude them. Known in-progress app-management operations stop the general tmp sweep with a deferred-cleanup error, rather than falsely reporting success after deleting active files. No claim is made that a non-cooperating third-party writer or OS tmp eviction is impossible. Abandoned staging directories remain subject to normal OS temporary-storage cleanup, not blind app cleanup.
2. Three delete paths (Clear Cache temp entries, Clear Cache orphaned backup entries, explicit backup removal) obtained NSFileCoordinator access via an awaited continuation and performed their mutation only after the system accessor had returned. The actual file operations are executed synchronously inside the coordinated accessor now, and the continuation resumes after the work or its error. Existing permissions and backup-selection policy remain intact.

The test suite uses fresh disposable fixtures, exercises real Foundation staging and deletion selection, and invokes the actual macOS file coordinator on disposable files. It also verifies shipping call sites and supplies finite subprocess timeouts. The app-level build and actual iPhone import/refresh with storage pressure remain separate checks.
