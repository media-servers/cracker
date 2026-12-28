<h1 align="center">
  <img src="icons/cracker_icon.png" alt="Cracker" width="144"><br>
  Cracker
</h1>

<p align="center">
  <strong>One Jellyfin client. Every screen. Built-in server admin.</strong><br>
  Android · Android TV · Linux · Windows · macOS · iOS · Web
</p>

<p align="center">
  <a href="https://github.com/media-servers/cracker/releases/latest"><strong>Download Cracker</strong></a> ·
  <a href="#features-at-a-glance">Features</a> ·
  <a href="#syncplay">SyncPlay</a> ·
  <a href="#server-admin-dashboard">Admin Dashboard</a> ·
  <a href="#building-from-source">Building</a> ·
  <a href="https://github.com/sponsors/media-servers">♡ Sponsor</a> ·
  <a href="#license">License</a>
</p>

<div align="center">

  [![Android Release Build](https://github.com/media-servers/cracker/actions/workflows/build-android.yml/badge.svg)](https://github.com/media-servers/cracker/actions/workflows/build-android.yml)
  [![Weekly Security Audit](https://github.com/media-servers/cracker/actions/workflows/weekly-security-audit.yml/badge.svg)](https://github.com/media-servers/cracker/actions/workflows/weekly-security-audit.yml)
  [![Latest Release](https://img.shields.io/github/v/release/media-servers/cracker?label=download&color=D48A2D)](https://github.com/media-servers/cracker/releases/latest)
  [![Get it on Obtainium](https://img.shields.io/badge/Obtainium-add%20app-D48A2D?logo=android&logoColor=white)](https://apps.obtainium.imranr.dev/redirect?r=obtainium://add/https://github.com/media-servers/cracker)
  [![License: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-blue.svg)](LICENSE)

</div>

Cracker is an opinionated fork of [Fladder](https://github.com/DonutWare/Fladder) (with SyncPlay patterns inspired by [Chudder](https://github.com/JenteJan/Chudder)) built with **Flutter** for [Jellyfin](https://jellyfin.org/) / Ferrofin servers. Watch together with real-time SyncPlay, manage your server and plugins directly from your phone, and install cleanly alongside other Jellyfin clients (`com.cheesy.cracker`).

## Features at a Glance

- **Unique Android package (`com.cheesy.cracker`)** — installs side-by-side with Fladder, Chudder, and the official Jellyfin app.
- **Smart server connection** — enter bare domains or LAN/Tailscale IPs without `http://` or `https://`; Cracker trims slashes and probes `https://` with automatic `http://` fallback (`usesCleartextTraffic` enabled).
- **Adaptive & Material You themed icon** — full-color cracker launcher icon across `production`/`development` flavors, notifications, splash screens, and TV banner, paired with a solid single-color `<monochrome>` vector layer padded inside the 66dp safe zone (Android 13+).
- **Full Fladder playback & library experience** — Direct Play, Transcode, offline downloads/sync, trickplay scrubbing, intro/credits skipping, comic book reader (`.cbz`, `.cbr`), Live TV, Seerr/Jellyseerr integration, and adaptive layouts for mobile, tablet, desktop, and TV.

## SyncPlay

Real-time Jellyfin SyncPlay powered by Jellyfin WebSocket (`SyncPlayCommand` / `SyncPlayGroupUpdate`) and REST APIs:

- Create, browse, join, and leave SyncPlay groups from **Settings → SyncPlay**.
- Live group state, participant list, and RTT latency ping readout (`ms`).
- Deduplicated real-time command tracking (`Play`, `Pause`, `Stop`, `Seek`, `Prev`, `Next`) and buffering/ready reporting.

## Server Admin Dashboard

Strictly gated to administrators (`user.policy.isAdministrator == true`) via `AdminGuard` + in-page checks (non-admins receive a `403` Access Denied screen). Split into dedicated routes and clean tabs — never cramped into one screen:

- **Overview (`/admin`)** — Server info (`ServerName`, `Version`, `OperatingSystem`, `Id`), active sessions (Direct Play vs Transcode status, remote **Stop** & **Send Message**), scheduled tasks (**Run Now** / **Stop**), and quick actions (**Scan All Libraries**, **Restart Server**, **Shutdown**) with confirmation dialogs.
- **Users & Permissions (`/admin/users`)** — Create/delete users and edit full `UserPolicy` settings (`IsAdministrator`, `IsDisabled`, `IsHidden`, downloads, deletion, media playback, video/audio transcoding, `EnableAllFolders` / `EnabledFolders`, and `MaxParentalRating`).
- **Settings & Plugins (`/admin/settings`)** — Organized into 4 tabs:
  - **Plugins:** Installed plugins with Enable/Disable, Uninstall, a prominent **Configure** button opening the plugin's HTML page directly in your browser, and Plugin Repositories.
  - **Server Config:** Edit core `ServerConfiguration` fields plus browser shortcuts for every Jellyfin dashboard settings section (General, Transcoding & Playback, Networking, Branding, API Keys, Plugins Catalog, Repositories, Scheduled Tasks, Logs).
  - **Libraries:** Virtual folders with **Scan All** and per-library refresh.
  - **Devices & Logs:** Connected devices, in-app log file viewer, and recent activity/errors.

## Download

Grab the latest signed `android-arm64` APK from [Releases](https://github.com/media-servers/cracker/releases/latest) or track updates via **Obtainium**.

## Building from Source

```bash
flutter pub get
dart run build_runner build --delete-conflicting-outputs
flutter build apk --release --target-platform android-arm64 --flavor production
```

## Self-Hosting with Docker

Run the Cracker Flutter Web (Wasm) app using the prebuilt multi-arch image from GitHub Container Registry (`ghcr.io/media-servers/cracker:latest`):

```bash
docker compose up -d
```

By default, Cracker is served at `http://localhost:8080` (override with `CRACKER_PORT=3000 docker compose up -d`).

> **Reverse proxy note:** If you terminate SSL upstream with **Caddy**, **Traefik**, or **Nginx Proxy Manager**, ensure these headers are preserved so multi-threaded WebAssembly (Skwasm / Web Workers) remains enabled:
> ```http
> Cross-Origin-Opener-Policy: same-origin
> Cross-Origin-Embedder-Policy: require-corp
> ```

## CI/CD & Security

- **Android Release Build** (`.github/workflows/build-android.yml`) — Builds & signs `android-arm64` APK with Java 21 (Temurin), verifies signature with `apksigner`, uploads artifact, and attaches `app-release.apk` to the GitHub Release.
- **Multi-Platform Release Builds** — Run on every push/merge to `main` and `v*` tags: Web (Wasm) + Docker GHCR (`build-docker-ghcr.yml`), iOS (`build-ios.yml`), Windows (`build-windows.yml`), macOS (`build-macos.yml`), and Linux (`build-linux.yml` — `.deb`, `.rpm`, Arch `.pkg.tar.zst`, and universal `.AppImage`).
- **Weekly Security Audit** (`.github/workflows/weekly-security-audit.yml`) — Runs weekly on Mondays at `02:00 UTC` (`flutter pub outdated`, `dart pub audit` / `osv-scanner`), applies safe upgrades (`flutter pub upgrade --tighten`), verifies `flutter analyze --no-fatal-infos` and `flutter test`, bumps `pubspec.yaml` version, updates `CHANGELOG.md`, and pushes to `main` (without explicitly invoking a build job).

## License

Cracker is based on [**Fladder**](https://github.com/DonutWare/Fladder) by **DonutWare** and all contributors, and licensed under the **GNU General Public License v3.0 (GPL-3.0)**. See [LICENSE](LICENSE).
