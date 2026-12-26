# SideStore

[![License: AGPL v3](https://img.shields.io/badge/License-AGPL%20v3-blue.svg)](https://www.gnu.org/licenses/agpl-3.0)
[![PRs Welcome](https://img.shields.io/badge/PRs-welcome-brightgreen.svg)](https://makeapullrequest.com)
[![Nightly archive](https://github.com/NightVibes33/SideStore/actions/workflows/global-theme.yml/badge.svg?branch=audit/glass-candidate)](https://github.com/NightVibes33/SideStore/actions/runs/51896750753)
[![Discord](https://img.shields.io/discord/949183273383395328?label=Discord)](https://dis.sidestore.io)

> SideStore is an untethered, community-driven alternative app store for non-jailbroken iOS devices.

**Community fork maintained by NightVibes33.** This is a modified nightly of [official SideStore](https://github.com/SideStore/SideStore), not an official upstream distribution.

[**Download the newest nightly IPA**](https://github.com/NightVibes33/SideStore/releases/download/nightly-20261226-appearance-favorites/SideStore.ipa) · [Release notes](https://github.com/NightVibes33/SideStore/releases/tag/nightly-20261226-appearance-favorites) · [All releases](https://github.com/NightVibes33/SideStore/releases)

## About SideStore

SideStore allows users to sideload applications onto their iOS devices using an Apple ID and personal development certificate. Apps can be refreshed to keep their development provisioning active. SideStore is a community-driven fork of [AltStore](https://github.com/rileytestut/AltStore), with an emphasis on an untethered sideloading experience.

For setup, installation and troubleshooting, see the [official SideStore documentation](https://docs.sidestore.io/). Continue to use Apple's supported signing requirements and the existing SideStore setup.

## What's different in this fork

- **Browse & sources:** bounded catalog operations for large source libraries, automatic incremental loading while scrolling, predictive image caching, source import/export and reliability improvements.
- **Favorites:** save apps with an outline/filled heart, search and sort saved apps, filter installed apps, and import/export favorites. Open Favorites from Settings or enable its optional tab in User Customizations; it updates without restarting.
- **Theme Manager:** independent light and dark palettes, System/Light/Dark/AMOLED appearance, HEX/color pickers, named themes, presets, import/export, and configurable expiry-badge colors.
- **Liquid Glass and previews:** supported app-owned glass styles, individual color/material controls, a News border toggle, in-flow previews that don't intercept editor scrolling, and an independent full-screen native preview.
- **App icons & polish:** 20 additional themed icons, selected-icon in-app splash, theme-aware navigation, My Apps heading, News scrolling and compact download-pill fixes.

### Verification & installation

The current unsigned nightly was built from [`aa98f59`](https://github.com/NightVibes33/SideStore/commit/aa98f5987bb5fcbbc17f056c29a139e0a0178b08) on Xcode 27.2. [All 30 archive steps passed](https://github.com/NightVibes33/SideStore/actions/runs/51896750753), including native regression suites, payload identity and alternate icon checks. Actual simulator checks verified preview scrolling, Browse/My Apps preview navigation and several theme controls; full simulator Favorites and relaunch verification remain pending. A prior unsigned simulator session could not access the App Group container. A green build is not a guarantee of physical-device behavior.

Use the same Apple ID/signing setup as your existing SideStore installation. Do not uninstall or clear the app's data just to update. The IPA is unsigned and requires normal signing before installation. Back up your sources/favorites before experimenting with nightly builds.

The previous [Browse Fix nightly](https://github.com/NightVibes33/SideStore/releases/tag/nightly-20261225-browse-fix) remains available as a rollback.

## Requirements and compilation

- macOS and compatible Xcode (nightly CI currently uses Xcode 27.2).
- Git with recursive submodules.
- `ldid` and `xcbeautify` for the project's unsigned IPA build.
- An iOS device supported by the deployment target, with a legitimate signing and provisioning setup.

See [CONTRIBUTING.md](./CONTRIBUTING.md) for project contribution and compilation guidance. The [build workflow](.github/workflows/global-theme.yml) documents the exact packaging and regression steps.

## Project overview

### SideStore

The AltStore app target contains the majority of SideStore's functionality, including app downloads, updates, source management and the user interface. The SideStore and Shared directories contain additional application and shared components.

### EM Proxy

[EM Proxy](https://github.com/jkcoxson/em_proxy) provides networking infrastructure used by SideStore with [LocalDevVPN](https://github.com/jkcoxson/LocalDevVPN) and the [Jitterbug](https://github.com/osy/Jitterbug) loopback method.

### Minimuxer

[Minimuxer](https://github.com/jkcoxson/minimuxer) is a lockdown muxer that operates within the iOS sandbox.

### Roxas

[Roxas](https://github.com/rileytestut/roxas) is Riley Testut's internal framework from AltStore, which simplifies common iOS development tasks.

## Contributing

Contributions are welcome! Report fork-specific issues in this repository and upstream issues to the original maintainers when applicable.

## Licensing

This project is licensed under the **AGPLv3 license**. Original SideStore and AltStore contributors retain their respective credits and licenses. See [LICENSE](./LICENSE).
