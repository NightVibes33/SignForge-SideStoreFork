# Integrated V7 reliability review

V6 base `40108a15b2ce21b40fb4fedcd7b5d3c5ab06c5b8`, six independently scoped heads; no changed-path overlap. Main and releases untouched. This is a candidate until complete CI and physical checks. No changes to signing/pairing policy.

| Scope | Frozen head | Evidence at integration |
|---|---|---|
| launch | `45f207982d90c31bac9444a453dbcc0d757c89c3` | Native SQLite 14,520 rows, bounded dirty set and notification ownership green |
| catalog | `6ede67baec702f65171c502616ab90bd50da5f66` | Native Combine 120 inputs peaked at 4 and 14,400-app catalog green |
| storage | `712e2c71ddfb0ad67b6e6f66b8515e9b70587524` | Focused CI pending; staged backup fixes |
| lifecycle | `06fe027d85e47ce8258cef86d57a26301f358a97` | Focused native CI pending; cancellation fixes |
| interface | `54cc1c41e080e2332a066fae1a2663daa4a95c9c` | Focused native UI CI pending; stale states |
| regressions | `83d44a94cdd1ca91ee7451c783124460ee83766a` | Native fixture and V6 binary artifact check green |

## Scope
- Cold launch: preserve fresh random sort IDs for every row but limit dirty managed objects to 384 per save (39 transactions instead of 2); paired native benchmark did not establish a speedup. Process-wide notification observer has a single callback after repeated manager construction.
- Add Source: four concurrent requests maximum, preserve input order, cancellation, visible mixed errors, prevent duplicate commit and retain failed selections for retry.
- Storage: fail honestly for copy/IO errors; reject malformed snapshot imports before rotating prior backup; preserve safe per-item atomic behavior (not global rollback).
- Lifecycle: cancel source download before/after registration and release individual canceled probe waiters.
- UI: avoid updating invalid placeholder/index after refresh, prevent closure retain cycles, coalesce log events and bound growth reads; preserve log selection.
- Test safeguards: opt-in destructive legacy UI reset only on disposable simulator; verify actual Mach-O platform/architecture for IPA executables and nested package. No real-device launch tested.

Deeper read-only investigation is ongoing separately: legacy database migration/load ordering, previous backup cache cleanup and rollback, interrupted import recovery, stale source refresh after removal, refresh completion registration/reentrancy, rarely-used UI actions/accessibility and incremental log decoding. Confirm with disposable fixtures before a subsequent isolated candidate. Real simulator smoke is a separate CI experiment; no device-dependent operations simulated.
