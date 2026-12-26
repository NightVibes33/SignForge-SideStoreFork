# SideStore

[![License: AGPL v3](https://img.shields.io/badge/License-AGPL%20v3-blue.svg)](https://www.gnu.org/licenses/agpl-3.0)
[![Build](https://github.com/NightVibes33/SideStore/actions/workflows/global-theme.yml/badge.svg?branch=audit/favorites-crash-candidate)](https://github.com/NightVibes33/SideStore/actions/runs/51903714185)

An enhanced community fork of [SideStore](https://github.com/SideStore/SideStore), maintained by NightVibes33. SideStore lets you sideload and refresh apps on non-jailbroken iOS devices using your Apple ID. This fork is not an official SideStore distribution.

**[Download SideStore.ipa](https://github.com/NightVibes33/SideStore/releases/download/nightly-20261226-browse-sources-fix/SideStore.ipa)** · [Release notes](https://github.com/NightVibes33/SideStore/releases/tag/nightly-20261226-browse-sources-fix)

## Features

- **Browse:** optimized large source libraries, automatic continuous loading and predictive artwork caching.
- **Favorites:** outline/filled hearts, saved-app library, search, filters, sorting, import/export and optional live Favorites tab.
- **Themes:** custom light/dark palettes, AMOLED, color and HEX controls, named themes and presets, Liquid Glass options, and full-screen previews.
- **Customization:** 20 additional app icons, selected-icon splash, configurable expiry color and optional News borders.
- **Reliability:** source backup/export, improved News scrolling, consistent navigation and rounded download buttons.

## Latest nightly

- Fixed the recursive Favorites initialization crash affecting Browse and source app lists.
- Preserved Favorites data and normal heart updates.
- All [31 build and regression steps](https://github.com/NightVibes33/SideStore/actions/runs/51903714185) passed, including the cold-start notification regression.
- The maintainer confirmed the corrected build works on an iPhone 16 running iOS 27.0.1.

The build is from [`75ea9fe`](https://github.com/NightVibes33/SideStore/commit/75ea9febb88748af3208eee8847e3ab754f04346). Previous broken releases have been withdrawn.

## Install or update

Download the unsigned IPA and sign it using your existing SideStore setup. Keep the same signing account and do not uninstall the existing app or delete its sources to update. See the [official SideStore setup guide](https://docs.sidestore.io/) for installation requirements.

## Build and contribute

See [CONTRIBUTING.md](./CONTRIBUTING.md) and the [nightly build workflow](.github/workflows/global-theme.yml). This nightly was built with Xcode 27.2. Report fork-specific issues here.

## License

AGPL-3.0. Built on [SideStore](https://github.com/SideStore/SideStore) and [AltStore](https://github.com/rileytestut/AltStore). Original contributor credits and licenses are retained.
