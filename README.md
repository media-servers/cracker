<h1 align="center">
  <br>
  <a href="https://github.com/media-servers/cracker"><img src="icons/cracker_icon.png" alt="Cracker" width="160"></a>
  <br>
  Cracker
  <br>
</h1>

<h4 align="center">A cross-platform Jellyfin / Ferrofin client with a built-in Server Admin Dashboard & Settings suite, built on <a href="https://flutter.dev/" target="_blank">Flutter</a> and based on <a href="https://github.com/DonutWare/Fladder" target="_blank">Fladder</a> (GPL-3.0).</h4>

<p align="center">
  <a href="#features">Features</a> •
  <a href="#server-admin-dashboard">Admin Dashboard</a> •
  <a href="#download">Download</a> •
  <a href="#building-from-source">Building</a> •
  <a href="#credits--license">Credits & License</a>
</p>

<div align="center">

  [![Android Release Build](https://github.com/media-servers/cracker/actions/workflows/android-build.yml/badge.svg)](https://github.com/media-servers/cracker/actions/workflows/android-build.yml)
  [![Daily Security Audit](https://github.com/media-servers/cracker/actions/workflows/daily-security-audit.yml/badge.svg)](https://github.com/media-servers/cracker/actions/workflows/daily-security-audit.yml)
  [![GitHub Release](https://img.shields.io/github/v/release/media-servers/cracker?display_name=tag)](https://github.com/media-servers/cracker/releases/latest)
  [![License: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-blue.svg)](LICENSE)

</div>

## Features

All upstream **Fladder** features are preserved intact, plus Cracker-specific enhancements:

- **Unique Android package (`com.vinayp.cracker`)** — installs cleanly alongside Fladder and other Jellyfin clients
- **Smart server URL handling** — accepts bare domains or IPs (strips whitespace/trailing slashes, tries `https://` with automatic `http://` fallback for LAN/Tailscale hosts, cleartext enabled)
- **Adaptive & Material You themed icon** — full-color cracker launcher icon with a solid single-color `<monochrome>` vector layer padded to the 66dp safe zone of the 108dp canvas (Android 13+)
- **Media playback & syncing** — Direct Play, Transcode, Offline sync/downloads, trickplay scrubbing, intro/credits skipping, comic reader (`.cbz`, `.cbr`), Live TV, Seerr integration
- **Cross-platform UI** — Android (+ TV), Web, Linux, Windows, macOS, iOS

## Server Admin Dashboard

Built strictly for server administrators (`user.policy.isAdministrator == true`), enforced both in navigation and via an `AutoRouteGuard` that redirects non-admins to a `403` Access Denied screen:

- **Overview (`/admin`)** — Server info (`ServerName`, `Version`, `OperatingSystem`, `Id`), active sessions with Direct Play / Transcode status and remote **Stop** / **Send Message** controls, scheduled tasks with one-tap **Run Now** / **Stop**, and quick actions (**Scan All Libraries**, **Restart Server**, **Shutdown**) with confirmation dialogs.
- **Users & Permissions (`/admin/users`)** — Create/delete users and edit full `UserPolicy` settings (`IsAdministrator`, `IsDisabled`, `IsHidden`, downloading, deletion, playback, video/audio transcoding, `EnableAllFolders` / `EnabledFolders`, and `MaxParentalRating`).
- **Libraries & Server Settings (`/admin/settings`)** — View virtual folders with per-library refresh, edit core `ServerConfiguration` fields (server name, metadata/cache paths, UI culture, Quick Connect), and inspect recent activity log entries & errors.
- **Responsive layout** — `NavigationRail` on tablet/desktop (`>= 720px`) and `NavigationBar` on mobile.

## Download

Grab the latest signed arm64 Android APK (`app-release.apk`) from the [Releases](https://github.com/media-servers/cracker/releases/latest) page.

## Building from Source

```bash
flutter pub get
dart run build_runner build --delete-conflicting-outputs
flutter build apk --release --target-platform android-arm64 --flavor production
```

## CI/CD Workflows

- **Android Release Build** (`.github/workflows/android-build.yml`) — Builds & signs `android-arm64` release APK on pushes to `main` and `v*` tags (Java 21 Temurin), verifies with `apksigner`, uploads artifact, and attaches to the latest GitHub Release.
- **Daily Security Audit** (`.github/workflows/daily-security-audit.yml`) — Runs daily at `02:00 UTC` (`flutter pub outdated`, `dart pub audit` / `osv-scanner`), applies safe `flutter pub upgrade --tighten`, verifies `flutter analyze` & `flutter test`, commits updates, and triggers a fresh Android build.

## Credits & License

Cracker is based on [**Fladder**](https://github.com/DonutWare/Fladder) by **DonutWare** and all its contributors.

Licensed under the **GNU General Public License v3.0 (GPL-3.0)** — see [LICENSE](LICENSE) for details.
