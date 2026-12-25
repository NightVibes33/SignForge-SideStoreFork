# Integrated SideStore reliability candidate (V4)

This development candidate combines six independent Astra 6.2 extra-high audits based on the working V3 and official SideStore source. The original [Browse Fix nightly](https://github.com/NightVibes33/SignForge-SideStoreFork/releases/tag/nightly-20261225-browse-fix) is unchanged and was tested by the maintainer. V4 is not yet device-verified.

| Audit | Source revision | Evidence |
| --- | --- | --- |
| Core services | `8fdac34c7e1a8491a875f633044ba6c7591cddfc` | [Core ledger](core-reliability.md); 409 Swift files parsed, 17 wiring checks, eight compiled regression groups passed on separate CI. |
| UI/lifecycle | `c2fa74976671dae83468d83c91d529bde1c7427a` | [UI ledger](../../Tests/UIReliability/COVERAGE.md) |
| Build/test quality | `6bddbd08b06d247499993a37b6e4ce25a25d0b8c` | Direct source regression harnesses; intentional command-failure regression. |
| Core Data model | `1350d99e7d660d548741575a934d216e092cbf78` | [Database regressions](../../scripts/tests/database-model/README.md); seven ordered relationships in model 17_7. |
| Extensions/settings | `f1be7f3f7e252ffbbfb032fbf5e4aa797c0a7177` | [Extensions ledger](../../audit-tests/extensions-settings/README.md) |
| Catalog/Browse | `df6c40ea2f0b2d6ee2f9b720527cc155d5d8b3f5` | [Catalog regressions](../../nightly-browse-fix/README.md) |

AppDelegate was reconciled separately in `51faf4fb4d7e20239dd2c08f53a6055a6b5dfbd0`. The app's original identity, security and signing model remain as upstream. Synthetic/source checks are not substitutes for an Xcode application build or physical iPhone tests. The combined nightly workflow runs all suites before packaging one unsigned IPA.
