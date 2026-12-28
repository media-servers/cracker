# Changelog

All notable changes to **Cracker** are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- Native Android **External Monitor / Secondary Display Mode** (`VideoPresentation` + `DisplayManager`) playing fullscreen video on a connected monitor while keeping controls on the phone screen (`95a5786`).
- Automated release changelog workflow (`.github/workflows/update-changelog.yml`).

### Changed
- Rewrote `README.md` to document all major Cracker features, casting/relay architecture, Web Wasm, Linux distro packages, and Docker self-hosting.
- Converted dependency security audit to run **weekly** (Mondays `02:00 UTC`) with version bump and `CHANGELOG.md` update, without explicitly invoking a build job (`77f6d52`).

### Fixed
- Located flavored macOS `.app` bundle inside `build/macos/Build/Products/Release-production/` during packaging (`77f6d52`).

## [v0.14.17] - 2026-12-28

### Added
- Merged Web (Wasm) and Docker (GHCR) builds into a single workflow with no duplicate compilation (`0e71644`).
- Packaged Linux builds for 4 major distro formats: `.deb`, `.rpm`, Arch `.pkg.tar.zst`, and universal `.AppImage` (`0e71644`).

### Fixed
- Resolved Windows MSVC `STL1011` (`<experimental/coroutine>`) build error by adding `_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS` (`0e71644`).
- Added `--flavor production` to iOS and macOS CI build commands (`0e71644`).
- Removed leftover Flutter counter smoke test (`test/widget_test.dart`) so all 18 tests pass in CI (`0e71644`).

### Changed
- Upgraded 98 compatible Flutter dependencies and tightened 58 constraints in `pubspec.yaml` (`36b9fcd`).

## [v0.14.16] - 2026-12-28

### Added
- Multi-stage Flutter Web (Wasm) `Dockerfile`, `docker/nginx.conf` (SPA fallback + COOP/COEP headers), `docker-compose.yml`, and GHCR multi-arch workflow (`a8c188f`).
- Web-only Wasm support (`web/index.html`, `web/_headers`, `web/README.md`) and separate platform build workflows (`59431ba`).
- One-tap **DLNA `AVTransport:1` SOAP** playback client (`lib/providers/cast/dlna_client.dart`) (`92c1bc1`).

### Changed
- Consolidated `/admin` and `/control_panel` into a single unified **Control Panel** with `ControlGuard` (`403`), `ControlPluginsPage`, and session Stop/Message actions (`92c1bc1`).
- Built GHCR Docker Web Wasm image using pinned `.fvmrc` Flutter version and added Docker pull instructions to GitHub Release notes (`ae89216`).
- Configured all platform builds to run on push/merge to `main` with a unified release tag (`ae89216`).

### Removed
- Redundant `lib/screens/admin/` and `lib/providers/admin/` modules and conflicting upstream Fladder workflows (`92c1bc1`).

## [v0.13.17] - 2026-12-27

### Added
- Per-socket physical Wi-Fi binding (`WifiDiscoveryHelper.kt` using `TRANSPORT_WIFI` + `NET_CAPABILITY_NOT_VPN`) so SSDP/mDNS discovery and LAN relay work while Tailscale VPN remains active (`9ba5c89`).
- Amazon Fire TV Stick / DIAL SSDP discovery (`urn:dial-multiscreen-org:service:dial:1`, `ssdp:all`), `WifiManager.MulticastLock`, required Android Wi-Fi permissions, XML metadata enrichment, and Miracast settings shortcut (`2dd710b`).
- Cast Relay and Share buttons on TV show episode detail screens (`1fce8b9`).
- One-tap CastV2 playback, About support links, and GitHub Sponsors (`c374eea`, `ff72939`).

### Fixed
- GitHub API headers, non-semver tag filtering, and refresh controls for Cracker releases in About/Updates (`303bd1e`, `116a284`).
