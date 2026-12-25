# SideStore latest nightly Browse fix (experimental)

Built from unmodified official SideStore develop revision `452e5f97796e8feae1725e7b15f4b1b0923c8a08` (2026-12-16), with only the two Browse-related source files overlaid from this directory. The original SignForge branches are not modified. The workflow uses the upstream original SideStore Release bundle identifier (`com.SideStore.SideStore`), native build scripts, and original signing configuration; the output still requires normal user signing.

## Changes
- Batch Core Data fault materialization (64 records) instead of preloading every visible app.
- Replace the per-item eager prototype-cell layout calculation with estimated cell sizing and real visible-cell measurement. This avoids constructing nested screenshot layouts for every offscreen catalog item.
- Avoid a redundant startup fetch; preserve full catalog filtering, sorting, searching, installation and source management. No arbitrary fetch limit or source removal.
- Recalculate card width with viewport changes.

## Verification
Workflow checks patch scope, builds the iOS application and validates the IPA archive and bundle identity. The 100+ source freeze is a performance hypothesis based on source analysis and offline reproduction; actual device performance and upgrade compatibility require testing. No database migration, reset, or signing changes.

Original files and modifications remain licensed AGPL-3.0 under upstream SideStore's license.
