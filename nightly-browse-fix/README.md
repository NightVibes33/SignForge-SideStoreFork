# SideStore Nightly reliability audit, revision 3

This maintained branch is based on the official SideStore develop revision `452e5f97796e8feae1725e7b15f4b1b0923c8a08` (Dec 16) and preserves the original `com.SideStore.SideStore` Release bundle identifier and signing configuration. The tested patches are now applied to the actual source tree on the maintained branch. No app-source schema changes. Normal user signing is required.

## Evidence and fixes

- Browse's storyboard actually loads FeaturedViewController first. The first two patches targeted the later BrowseViewController. The landing screen used five fetched-results controllers on the main context, with presentation limits rather than fetch limits. It now fetches object IDs in a private context and renders recent apps, categories, and six sources per page, with at most five apps per source.
- Browse search/filter views load one 48-app page asynchronously, with a one-record sentinel, debounced incoming search and a page footer so global search results can advance beyond the first page.
- Source refresh concurrency is bounded to four complete network/decode operations; a failed persistence save is reported rather than logged and returned as success.
- Sources cells obtain catalog counts and recent dates off the UI thread. First-app icon/tint fallback no longer converts the entire ordered set to an array. Failed source deep links now clear loading and present the error.
- Source-only local text export is implemented in Backup & Restore, with user-selected URLs and a review warning. Credential-bearing/query/fragment URLs are omitted with notice; this is not an account export and is not a complete backup of those omitted private URLs. No external transmission.
- Reusable artwork prefetchers track request ownership and actual cell/item identity; canceled tasks no longer erase a replacement task or update the wrong cell. Source Detail no longer unnecessarily configures child cells twice.
- Storage Explorer performs recursive size scans off the main actor, ignores superseded reads, reports read errors, and uses strict comparisons for equal sort keys. No destructive file-operation changes.

## Verification
The revision-3 release used three synthetic regression scripts to exercise bounded Core Data fetches with 120 sources / 14,400 apps, source refresh and export logic, storage comparators, and artwork request ownership. CI builds and checks the exact IPA archive identity. All three suites and the build passed; the maintainer confirmed Browse opens on their iPhone with the exact original IPA. Other real-device behaviors remain unverified. Keep the existing install and use the same signing account for an in-place update; if update is rejected, don't delete SideStore.
 
Astra audit source branches: `bda02a751bb569b2c829ebf98beac61c470b71ac`, `3dd98f8c0213aebe051f745176d49fe8855c404d`, `6d8292c5a7c860197b6a35c72c2736009327a902`. All upstream code and changes retain AGPL-3.0 licensing.

## Running the current tests

From the repository root on macOS with Swift and Python 3 installed:

```sh
python3 nightly-browse-fix/test-catalog-query.py
python3 nightly-browse-fix/ReliabilityRegression.py
bash nightly-browse-fix/test-prefetch-requests.sh
```

The catalog test runs the shipping Browse request builder against fixture Core Data entities and a temporary SQLite catalog. It does not instantiate the UIKit landing screen or time real scrolling. The other tests read the shipping source paths, not the archived Swift snapshots beside this document. The source scheduling test gates the first wave explicitly instead of assuming a fixed delay implies overlap. The snapshots remain historical evidence only: editing the app does not require editing a second copy.
