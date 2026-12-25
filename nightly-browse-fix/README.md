# SideStore Nightly Browse fix, revision 2 (experimental)

This branch builds official SideStore develop revision `452e5f97796e8feae1725e7b15f4b1b0923c8a08` (2026-12-16), using the upstream release bundle identifier `com.SideStore.SideStore`. No account, signing, source database schema, or installed-app management changes. The original fork branches are untouched.

The first candidate only batched Core Data materialization and removed eager layouts. It still froze with 100+ sources on the user's phone.

## Revision 2
- Replace Browse's synchronous FRC with background persistent-store queries returning a maximum of 49 managed object IDs (48 app cards plus one next-page sentinel).
- Keep only one page of 48 actual app objects on the main thread. Use previous/next chevrons and a page indicator. Search applies to the full catalog, not just the current page.
- Preserve all source data, sorting, category and source filtering, details, install/update actions, pull-to-refresh, and existing card design.
- Debounce search, suppress stale results, and fetch icons only for configured cells. No source deletion or catalog cap.
- Log result count and fetch duration, no source URLs or account information.

## Verification
CI runs a synthetic Core Data store test with 120 sources and 14,400 apps, checks bounded pages, page uniqueness, final page, full-catalog search, and source relationship filtering. It then builds the IPA and validates its bundle ID, integrity and nightly version. This synthetic test does not reproduce all of the app's UI or guarantee actual phone performance. Install in place using the same signing account, and do not delete the existing SideStore if the upgrade is rejected. Upstream's Export Sources control is debug-only and not implemented; no source backup claim is made.

SideStore and modified source files retain upstream AGPL-3.0 licensing.
