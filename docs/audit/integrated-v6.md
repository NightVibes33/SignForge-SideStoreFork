# Integrated V6 reliability review

Candidate built from V5 `33dab659eeba23b3900c6433673497b637df3d44` using six independently scoped review heads, with no overlapping changed paths. Stable V3 release and main are not changed. V5 is CI verified; V6 requires its own archive and device validation. All review changes concern ordinary app reliability; no signing or entitlement redesign.

| Review | Exact source head | Evidence at integration |
|---|---|---|
| browse | `f05a18dd73eeec7684562997c92764497ffec938` | Previous head native green; final reuse regression pending |
| core | `0daaff81687eff57209a1887df2fdd5d99122b56` | Final targeted CI queued |
| db | `914d699210274f035cab596903f1183c36b03f32` | Six native regressions passed |
| extensions | `d99409da59c1b2a8061865b0d53d1fb477b0a08e` | Initial native tests passed; final expiry checks queued |
| ui | `06fd7b3d34240ebeee2c6837c79fb9ed498d443d` | Final native UI tests passed |
| testing | `506f4d20027e64ac633cb8fb8ad23a73d7592f80` | Native Linux ordered-map red→green and 14,400 mutations; macOS XCTest queued |

## Scope
- Browse: background batched live-ID validation; empty pull-to-refresh; source artwork and reuse ownership; preview and feed failure handling; stale Add Source status suppression.
- Core: completion ownership, cancellation and background lease cleanup, per-bundle progress reservation.
- Persistence: consistent live database export, partial multi-store startup recovery, missing backup validation, staged per-item restore and honest copy failures. Restore is not globally atomic across all items.
- UI: News sizing/keepalive and late artwork or progress, backup picker handoff, stable-ID error deletion.
- Extensions: no refresh during Siri confirmation, deduplicated callbacks, visible-icon-only widget loading, stable widget identity, finite countdown and exact expiry timeline.
- Tests: bounded ordered-map deletion reproduction and differential mutations; stricter archive identity including nested backup and widget. No claim the utility bug caused Browse freezes.

Known follow-up: profile startup catalog randomization on large real databases before changing semantics. Verify upgrade in place, infinite scroll with many sources, offline recovery, cancel import, disposable backup and widgets on a real iPhone. No zero-defect claim.
