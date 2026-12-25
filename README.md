# SideStore

**Community fork by NightVibes33.** This branch follows official [SideStore](https://github.com/SideStore/SideStore) and includes the tested Browse reliability fixes. It is not an official SideStore distribution.

[Download the Browse Fix nightly](https://github.com/NightVibes33/SignForge-SideStoreFork/releases/tag/nightly-20261225-browse-fix) · [Changes and verification](nightly-browse-fix/README.md)

> SideStore is an *untethered, community driven* alternative app store for non-jailbroken iOS devices 

[![License: AGPL v3](https://img.shields.io/badge/License-AGPL%20v3-blue.svg)](https://www.gnu.org/licenses/agpl-3.0)
[![PRs Welcome](https://img.shields.io/badge/PRs-welcome-brightgreen.svg)](https://makeapullrequest.com)
[![Nightly SideStore build](https://github.com/NightVibes33/SignForge-SideStoreFork/actions/workflows/nightly.yml/badge.svg)](https://github.com/NightVibes33/SignForge-SideStoreFork/actions/workflows/nightly.yml)
[![Discord](https://img.shields.io/discord/949183273383395328?label=Discord)](https://dis.sidestore.io)

![Alt](https://repobeats.axiom.co/api/embed/3a329ce95955690b9a9366f8d5598626a847d96c.svg "Repobeats analytics image")

SideStore is an iOS application that allows you to sideload apps onto your iOS device with just your Apple ID. SideStore resigns apps with your personal development certificate, and then uses a [specially designed VPN](https://github.com/jkcoxson/em_proxy) in order to trick iOS into installing them. SideStore will periodically "refresh" your apps in the background, to keep their normal 7-day development period from expiring.

SideStore's goal is to provide an untethered sideloading experience. It's a community driven fork of [AltStore](https://github.com/rileytestut/AltStore), and has already implemented some of the community's most-requested features.

(Contributions are welcome! 🙂)

## Requirements
- macOS with Xcode (the verified nightly was built on the `macos-26` runner)
- Git with recursive submodules
- `ldid` and `xcbeautify` for the unsigned IPA build

The iOS deployment targets and native dependencies follow the pinned official SideStore source.
## Project Overview

### SideStore
SideStore is a just regular, sandboxed iOS application. The AltStore app target contains the vast majority of SideStore's functionality, including all the logic for downloading and updating apps through SideStore. SideStore makes heavy use of standard iOS frameworks and technologies most iOS developers are familiar with.

### EM Proxy
[EM Proxy](https://github.com/jkcoxson/em_proxy) powers the defining feature of SideStore: untethered app installation. By leveraging a custom-built App Store app with additional entitlements ([LocalDevVPN](https://github.com/jkcoxson/LocalDevVPN)) to create the VPN tunnel for us, it allows SideStore to take advantage of [Jitterbug](https://github.com/osy/Jitterbug)'s loopback method without requiring a paid developer account.

### Minimuxer
[Minimuxer](https://github.com/jkcoxson/minimuxer) is a lockdown muxer that can run inside iOS’s sandbox. It replicates Apple’s usbmuxd protocol on macOS to “discover” devices to interface with LocalDevVPN on-device.

### Roxas
[Roxas](https://github.com/rileytestut/roxas) is Riley Testut's internal framework from AltStore used across many of their iOS projects, developed to simplify a variety of common tasks used in iOS development.

We're hoping to eventually eliminate our dependency on it, as it increases the amount of unnecessary Objective-C in the project.

## Nightly Browse fix

The verified nightly preserves the original `com.SideStore.SideStore` archive bundle identifier. Browse was confirmed fixed by the maintainer on an iPhone after installing over the existing app. To update, use the same signing account; do not uninstall SideStore or delete your sources.

Main contains the actual upstream source tree with the 12 changes applied, rather than relying on a build-time patch. The GitHub Actions workflow compiles this tree and runs the catalog, reliability and artwork regression suites. [Download the exact tested IPA](https://github.com/NightVibes33/SignForge-SideStoreFork/releases/download/nightly-20261225-browse-fix/SideStore.ipa).

## Contributing/Compilation Instructions

Please see [CONTRIBUTING.md](./CONTRIBUTING.md)

## Licensing

This project is licensed under the **AGPLv3 license**.
