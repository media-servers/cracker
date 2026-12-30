<h1 align="center">
  <img src="icons/cracker_icon.png" alt="Cracker" width="144"><br>
  Cracker
</h1>

<p align="center">
  <strong>One Jellyfin client. Every screen. Built-in server admin.</strong><br>
  Android · Android TV · iOS · Windows · macOS · Linux · Web (Wasm) · Docker
</p>

<p align="center">
  <a href="https://github.com/media-servers/cracker/releases/latest"><strong>Download Cracker</strong></a> ·
  <a href="#features">Features</a> ·
  <a href="#syncplay--casting">SyncPlay &amp; Casting</a> ·
  <a href="#unified-admin--control-panel">Control Panel</a> ·
  <a href="#self-hosting-with-docker">Docker</a> ·
  <a href="CHANGELOG.md">Changelog</a> ·
  <a href="https://github.com/sponsors/media-servers">♡ Sponsor</a> ·
  <a href="#license">License</a>
</p>

<div align="center">

  [![Android Release Build](https://github.com/media-servers/cracker/actions/workflows/build-android.yml/badge.svg)](https://github.com/media-servers/cracker/actions/workflows/build-android.yml)
  [![Web & Docker (GHCR)](https://github.com/media-servers/cracker/actions/workflows/build-docker-ghcr.yml/badge.svg)](https://github.com/media-servers/cracker/actions/workflows/build-docker-ghcr.yml)
  [![Weekly Security Audit](https://github.com/media-servers/cracker/actions/workflows/weekly-security-audit.yml/badge.svg)](https://github.com/media-servers/cracker/actions/workflows/weekly-security-audit.yml)
  [![Latest Release](https://img.shields.io/github/v/release/media-servers/cracker?label=download&color=D48A2D)](https://github.com/media-servers/cracker/releases/latest)
  [![Get it on Obtainium](https://img.shields.io/badge/Obtainium-add%20app-D48A2D?logo=android&logoColor=white)](https://apps.obtainium.imranr.dev/redirect?r=obtainium://add/https://github.com/media-servers/cracker)
  [![License: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-blue.svg)](LICENSE)

</div>

**Cracker** (`com.cheesy.cracker`) is a cross-platform Flutter client for [Jellyfin](https://jellyfin.org/) / Ferrofin servers, forked from [Fladder](https://github.com/DonutWare/Fladder) (GPL-3.0) with SyncPlay patterns inspired by [Chudder](https://github.com/JenteJan/Chudder). It installs cleanly alongside other Jellyfin clients, keeps full upstream playback and library support, and adds one-tap Tailnet-to-LAN casting, native dual-screen external monitor playback, a unified admin Control Panel, WebAssembly web support, and multi-platform CI/CD.

---

## Screenshots

<p align="center">
  <img src="docs/screenshots/home.png" alt="Cracker Home" width="22%">
  <img src="docs/screenshots/cast_sheet.png" alt="Cracker Cast Sheet" width="22%">
  <img src="docs/screenshots/dark_remote.png" alt="AMOLED Dark Remote" width="22%">
  <img src="docs/screenshots/web_player.png" alt="Hands-off Web Relay" width="31%">
</p>

---

## Features

### 1. Media Browsing & Library
- **Home / Dashboard:** Continue Watching, Next Up, latest media rows, dedicated **Music** dashboard mode, customizable home preferences, and pull-to-refresh with real-time **Jellyfin WebSocket** updates.
- **Libraries & Discovery:** Movies, TV Shows, Episodes, Music, Books, Photos, Collections, Playlists, and Favourites with advanced filtering, sorting, and global/in-library search.
- **Live TV & EPG:** Channels, program guide (EPG), and tuner/DVR management via the Control Panel.
- **Seerr Integration:** Built-in Jellyseerr / Overseerr dashboard, search, user profile, and media requests.
- **Metadata Editing:** Edit item metadata directly from detail views alongside related items, **Share**, and **Cast** actions (on both Movies and Episodes).

### 2. Playback & Viewers
- **Video Player:** Embedded native Android **ExoPlayer** (`VideoPlayerActivity.kt`) and Flutter player UI with Picture-in-Picture (PiP), trickplay thumbnail scrubbing, skip intro/outro overlays, chapter picker, audio/subtitle track selection, playback speed picker, refresh-rate matching, and screensaver support.
- **Music & Audio:** Background playback via `audio_service` with media button controls and synced lyrics.
- **Book & Photo Viewers:** Built-in eBook/comic viewer (`.cbz`, `.cbr`) and photo viewer.

### 3. SyncPlay & Casting
- **SyncPlay (Chudder-aligned):** Group creation, browsing, joining, and leaving from the main screen; clock synchronization (`time_sync_service.dart`); WebSocket `SyncPlayCommand` / `SyncPlayGroupUpdate` handling; and group queue support.
- **One-Tap Cast Relay (Tailnet → LAN):** On-device HTTP relay proxy (`lib/wrappers/players/local_media_proxy.dart`) that fetches remote/Tailscale Jellyfin streams and re-serves them over plain LAN HTTP with byte-range seeking, CORS, DLNA headers, secret path tokens, and SRT → WebVTT conversion.
- **Per-Socket Physical Wi-Fi Binding (`WifiDiscoveryHelper.kt`):** Binds SSDP (`239.255.255.250:1900`) and mDNS (`224.0.0.251:5353`) sockets directly to `TRANSPORT_WIFI` + `NET_CAPABILITY_NOT_VPN` with `WifiManager.MulticastLock`, keeping **Tailscale VPN** (`100.x.x.x`) active for upstream media fetches while excluding Tailscale CGNAT (`100.64.0.0/10`) from advertised relay URLs.
- **Multi-Protocol Discovery & Control:**
  - **Google Cast (CastV2)** TLS one-tap playback & controls.
  - **DLNA `AVTransport:1` SOAP** one-tap playback (`SetAVTransportURI`, `Play`, `Pause`, `Stop`) for Smart TVs and DLNA renderers.
  - **Amazon Fire TV Stick / DIAL** discovery (`urn:dial-multiscreen-org:service:dial:1`, `device:dial:1`, `ssdp:all`) with UPnP XML friendly name/model enrichment.
  - **Mirror via Android Cast / Miracast** quick-launch shortcut (`Settings.ACTION_CAST_SETTINGS`).
- **Android External Monitor / Secondary Display Mode:** Native dual-screen presentation mode (`VideoPresentation.kt` + `DisplayManager`) that renders fullscreen, controller-free video (with subtitles) on a connected USB-C/HDMI or wireless secondary display while keeping playback controls active on the phone screen (with one-tap **Move to Phone** / **External Display** toggling).

### 4. Offline Sync, Auth & Security
- **Offline Downloads & Syncing:** Background downloads, offline media tracking, sync status overlay, and foreground data-sync service.
- **Smart Server Connection:** Accepts bare domains and LAN/Tailscale IPs without `http://` or `https://` — trims slashes and probes `https://` with automatic `http://` fallback (`usesCleartextTraffic` enabled).
- **Auth & Privacy:** Quick Connect login, biometric app lock, incognito mode, battery optimization helper, and deep links (`cracker://` and `fladder://`).
- **In-App Updates:** Fetches & filters semver releases and APK assets directly from `media-servers/cracker` with manual refresh and GitHub fallback links.

### 5. Unified Admin / Control Panel
Strictly gated to administrators (`user.policy.isAdministrator == true`) via `ControlGuard` (non-admins receive a `403 — Administrators Only` screen):
- **Dashboard:** Server info, active sessions (Direct Play vs Transcode status with remote **Stop** & **Message** actions), active tasks, storage paths, and quick actions (**Scan All Libraries**, **Restart Server**, **Shutdown**).
- **Users & Permissions:** Create/delete users and edit full `UserPolicy` toggles.
- **Libraries & Live TV:** Manage virtual folders, per-library refreshes, and Live TV tuners/EPG.
- **Plugins & Web Settings:** Installed plugins with **Configure** buttons that open Jellyfin's HTML plugin configuration pages directly in the browser, uninstall support, plus shortcuts for every Jellyfin web dashboard section (General, Transcoding, Networking, Branding, API Keys, Plugin Catalog/Repositories, Tasks, Logs).
- **Devices & Logs:** Connected devices and server activity monitoring.

### 6. Multi-Platform & Web (Wasm) Support
Release packages are built automatically on every push/merge to `main` and `v*` release tags:
- **Android:** Signed ARM64 APK (`build-android.yml`) — Material You adaptive + monochrome biscuit icon (`com.cheesy.cracker`), Android TV leanback launcher & banner.
- **iOS:** Unsigned IPA (`build-ios.yml`, `--flavor production`).
- **Windows:** x64 release zip (`build-windows.yml`).
- **macOS:** Release `.app` zip (`build-macos.yml`, `--flavor production`).
- **Linux:** 4 major distro packages (`build-linux.yml`) — **Debian/Ubuntu** (`.deb`), **Fedora/RHEL/openSUSE** (`.rpm`), **Arch Linux** (`.pkg.tar.zst`), and **Universal** (`.AppImage`).
- **Web (Wasm) & Docker:** Compiled **once** (`build-docker-ghcr.yml`) via `flutter build web --release --wasm` with automatic `dart2js` fallback for older browsers, producing both `cracker-web-wasm.zip` and the multi-arch GHCR container image. Wasm is strictly Web-only (`kIsWeb` / `dart.library.js_interop`); native players remain completely untouched. Multi-threaded Wasm requires:
  ```http
  Cross-Origin-Opener-Policy: same-origin
  Cross-Origin-Embedder-Policy: require-corp
  ```
  See [web/README.md](web/README.md) for hosting details.

---

## Self-Hosting with Docker

Run the Cracker Flutter Web (Wasm) app using the prebuilt multi-arch image (`linux/amd64`, `linux/arm64`) from GitHub Container Registry:

```bash
docker compose up -d
```

Default URL: `http://localhost:8080` (override with `CRACKER_PORT=3000 docker compose up -d`).

> **Reverse proxy note:** If you terminate SSL upstream with **Caddy**, **Traefik**, or **Nginx Proxy Manager**, preserve these headers so multi-threaded WebAssembly (Skwasm / Web Workers) remains enabled:
> ```http
> Cross-Origin-Opener-Policy: same-origin
> Cross-Origin-Embedder-Policy: require-corp
> ```

---

## Changelog & Releases

- Grab the latest downloads and Docker pull commands from [GitHub Releases](https://github.com/media-servers/cracker/releases/latest) (or track Android APKs via **Obtainium**).
- Full version history is maintained automatically in [CHANGELOG.md](CHANGELOG.md).

## Building from Source

```bash
flutter pub get
dart run build_runner build --delete-conflicting-outputs
flutter build apk --release --target-platform android-arm64 --flavor production
```

For Web (Wasm):
```bash
flutter build web --release --wasm
```

## CI/CD & Security

- **Multi-Platform Builds:** `build-android.yml`, `build-docker-ghcr.yml` (Web Wasm + GHCR), `build-ios.yml`, `build-windows.yml`, `build-macos.yml`, and `build-linux.yml` (`.deb`, `.rpm`, `.pkg.tar.zst`, `.AppImage`) run on pushes to `main` and `v*` tags.
- **Automated Changelog:** `update-changelog.yml` updates `CHANGELOG.md` and GitHub Release notes on every `v*` release tag (using `[skip ci]` to avoid loops).
- **Weekly Security Audit:** `weekly-security-audit.yml` runs every Monday at `02:00 UTC` (`flutter pub outdated`, `dart pub audit` / `osv-scanner`), applies safe upgrades (`flutter pub upgrade --tighten`), verifies `flutter analyze --no-fatal-infos` and `flutter test`, bumps `pubspec.yaml`, and updates `CHANGELOG.md`.

## License

Cracker is based on [**Fladder**](https://github.com/DonutWare/Fladder) by **DonutWare** and all contributors, and licensed under the **GNU General Public License v3.0 (GPL-3.0)**. See [LICENSE](LICENSE).
