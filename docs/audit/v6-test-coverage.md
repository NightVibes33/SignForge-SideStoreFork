# What these checks actually establish

The integrated V5 build compiled an unsigned IPA and exercised native fixtures against selected production code. It did **not** drive UIKit on a real device or run the repository’s ordered-map XCTest cases.

## New regression gates

* `python3 scripts/tests/ordered-maps/run.py` compiles the checked-out TreeMap, bounds each native process, checks replacement of a two-child root, checks order and red/black invariants against a standard dictionary after 14,400 deterministic mutations, and runs the existing TreeMap/LinkedHashMap XCTest suites. It uses macOS Swift/XCTest but does not boot an iPhone simulator. A data structure regression is not proof of a call site in Browse.
* `python3 scripts/ci/test_nightly_payload.py` exercises rejection of stale/missing/mismatched components, including corrupt nested ZIPs and duplicate entries. Its fake binary fixture is **not** proof that an IPA can run.
* After the real build in CI, run `python3 scripts/ci/check_nightly_payload.py SideStore.ipa --commit "$GITHUB_SHA" --run-number "$GITHUB_RUN_NUMBER"`. This checks host, widget and nested SideBackup packaging plus the producing nightly build identity. It does not validate every byte of machine code, signing/provisioning, launch, or upgrade behavior.

## Short device checklist (disposable data only)

1. Update over the existing installation using the same signing account; do not uninstall. Before and after, compare source counts and confirm previously installed apps are still listed.
2. Cold-open Browse with the actual 100+ source catalog. Scroll past six source shelves and past 48 apps in a grid, reverse direction, and change the search while another batch loads. Look for a freeze, duplicate rows, a blank screen, or a jump to the top.
3. Repeat with Wi-Fi offline on the already-cached catalog, return from the background, then reconnect. Existing rows should stay navigable; a refresh failure must not display success.
4. Open and cancel an import. Use **only a disposable test app** if checking backup/export/restore; don't replace the user's sole backup for testing.
5. Check an already-configured widget after refresh. Record the build, actions, expected/actual behavior, and whether relaunch helps. Do not share signing credentials or private source URLs.
