<p align="center">
  <img src="icons/cracker_icon.png" alt="Cracker" width="96" />
</p>

<h1 align="center">Cracker</h1>

<p align="center">
  <em>The Tailnet-safe Fladder fork with zero-code <code>cracker.local</code> web casting, SyncPlay bridging, and wired external displays.</em>
</p>

<p align="center">
  <a href="https://github.com/media-servers/cracker/releases/latest">
    <img src="https://img.shields.io/github/v/release/media-servers/cracker?label=Latest%20Release&color=D48A2D" alt="Latest Release" />
  </a>
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/License-GPL--3.0-blue.svg" alt="License: GPL-3.0" />
  </a>
  <img src="https://img.shields.io/badge/Platforms-Android%20%7C%20iOS%20%7C%20Desktop%20%7C%20Web-22C55E" alt="Platforms" />
  <a href="https://raw.githubusercontent.com/media-servers/cracker/main/apps.json">
    <img src="https://img.shields.io/badge/AltStore%20%2F%20SideStore-apps.json-0EA5E9" alt="AltStore / SideStore" />
  </a>
</p>

<p align="center">
  <a href="https://github.com/media-servers/cracker/releases/latest"><strong>Download Latest Release</strong></a>
  &nbsp;&bull;&nbsp;
  <a href="#ios-altstore--sidestore">AltStore / SideStore Source</a>
  &nbsp;&bull;&nbsp;
  <a href="#docker--web-wasm">Docker (GHCR)</a>
  &nbsp;&bull;&nbsp;
  <a href="#why-cracker">Features</a>
</p>

---

## Screenshots — Mobile

<table>
  <tr>
    <td align="center" width="50%">
      <p><b>Home &amp; Continue Watching</b></p>
      <img src="docs/screenshots/home.png" width="300" alt="Home &amp; Continue Watching" />
      <p><sub>Resume playback, browse latest movies, and jump straight into SyncPlay groups.</sub></p>
    </td>
    <td align="center" width="50%">
      <p><b>Cast Sheet (LAN / Tailscale / <code>cracker.local</code>)</b></p>
      <img src="docs/screenshots/cast_sheet.png" width="300" alt="Cast Sheet (cracker.local)" />
      <p><sub>LAN/Hotspot, Tailscale, and Split DNS <code>.local</code> relay URLs, Google Cast / DLNA / AirPlay receivers, phone-side tracks, and SyncPlay status.</sub></p>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <p><b>AMOLED Dark Remote</b></p>
      <img src="docs/screenshots/dark_remote.png" width="300" alt="AMOLED Dark Remote" />
      <p><sub>True-black remote with seek bar, &plusmn;10s/&plusmn;30s skips, track pickers, and screen blackout mode.</sub></p>
    </td>
    <td align="center" width="50%">
      <p><b>Admin Control Panel</b></p>
      <img src="docs/screenshots/admin_panel.png" width="300" alt="Admin Control Panel" />
      <p><sub>Role-gated server dashboard for active sessions, users, libraries, Live TV, and plugin config.</sub></p>
    </td>
  </tr>
</table>

---

## Screenshots — TV & Desktop

<div align="center">
  <h3>Hands-Off TV Web Player (<code>http://cracker.local</code>)</h3>
  <img src="docs/screenshots/web_player.png" width="820" alt="Hands-Off TV Web Player" />
  <p><sub>HLS.js player with full-duration seeking, standalone WebVTT subtitles (<code>/subtitles.vtt</code>), and SyncPlay controlled straight from your phone.</sub></p>
</div>

---

## Why Cracker?

| Feature | What It Does |
|---|---|
| **On-Demand HLS.js Web Relay** | Binds <code>0.0.0.0</code> (port <code>80</code> first on Android 13+, fallback <code>3500&ndash;4499</code>) and surfaces copyable <strong>LAN / Hotspot</strong>, <strong>Tailscale</strong> (<code>100.x.y.z</code>), and <strong><code>cracker.local</code></strong> URLs with zero code to type on TVs. |
| **Receiver-Smart Audio &amp; Subtitles** | Sends direct upstream URLs to native receivers (Kodi / DLNA) for lossless surround &amp; PGS/VobSub, and drives HLS.js + standalone WebVTT (<code>/subtitles.vtt</code>) in browser <code>#subtitle-overlay</code>. |
| **SyncPlay + Cast Bridge** | Group <code>Play</code> / <code>Pause</code> / <code>Seek</code> / <code>Stop</code> drives the cast target and suppresses double audio on the phone. |
| **Wired External Display Mode** | Dedicated secondary screen UI on Android (<code>VideoPresentation</code> + <code>DisplayManager</code>) and USB-C/HDMI iPhones (<code>UIWindowSceneSessionRoleExternalDisplay</code>). |
| **Multi-Protocol Casting** | One-tap Google Cast (CastV2), DLNA <code>AVTransport</code> SOAP, AirPlay 2, and AMOLED Dark Remote with background keep-alive. |
| **Admin Control Panel &amp; Auto-Updater** | Role-gated (<code>isAdministrator == true</code>) Jellyfin dashboard plus prompt-free Android updates via <code>PackageInstaller.Session</code>. |

---

## Quick Install

<details open>
<summary><strong>Android (Signed APK &amp; In-App Updater)</strong></summary>

1. Download <code>cracker-&lt;version&gt;.apk</code> from <a href="https://github.com/media-servers/cracker/releases/latest">GitHub Releases</a> (or track via <a href="https://apps.obtainium.imranr.dev/redirect?r=obtainium://add/https://github.com/media-servers/cracker">Obtainium</a>).
2. Verify integrity against the attached <code>SHA256SUMS.txt</code>:
   ```bash
   sha256sum -c SHA256SUMS.txt --ignore-missing
   ```
3. Future updates can be installed directly inside Cracker from <strong>Settings &rarr; Updates</strong>.

</details>

<details id="ios-altstore--sidestore">
<summary><strong>iOS (AltStore / SideStore)</strong></summary>

Add Cracker&rsquo;s auto-updating source URL in **AltStore** or **SideStore**:

```text
https://raw.githubusercontent.com/media-servers/cracker/main/apps.json
```

Or download <code>cracker-ios-unsigned.ipa</code> directly from <a href="https://github.com/media-servers/cracker/releases/latest">GitHub Releases</a>.

</details>

<details id="docker--web-wasm">
<summary><strong>Docker &amp; Web (Wasm via GHCR)</strong></summary>

Run the multi-arch Flutter Web (Wasm) image (<code>linux/amd64</code>, <code>linux/arm64</code>) on port <code>8080</code>:

```bash
docker compose up -d
```

Or run directly from GitHub Container Registry:

```bash
docker run -d --name cracker -p 8080:80 --restart unless-stopped ghcr.io/media-servers/cracker:latest
```

> **Reverse proxy note:** Preserve <code>Cross-Origin-Opener-Policy: same-origin</code> and <code>Cross-Origin-Embedder-Policy: require-corp</code> if terminating SSL upstream so multi-threaded WebAssembly stays enabled.

</details>

<details>
<summary><strong>Desktop (Linux, Windows, macOS) &amp; Building from Source</strong></summary>

- **Linux:** <code>.deb</code>, <code>.rpm</code>, <code>.pkg.tar.zst</code>, and <code>.AppImage</code> on <a href="https://github.com/media-servers/cracker/releases/latest">GitHub Releases</a>.
- **Windows / macOS:** Release zip archives built automatically on every push to <code>main</code> and <code>v*</code> tag.

```bash
flutter pub get
dart run build_runner build --delete-conflicting-outputs
flutter build apk --release --target-platform android-arm64 --flavor production
```

</details>

---

## Credits &amp; Open Media Notice

- Built on [**Fladder**](https://github.com/DonutWare/Fladder) by **DonutWare** and contributors, with SyncPlay patterns inspired by [**Chudder**](https://github.com/JenteJan/Chudder). Licensed under the **GNU General Public License v3.0 (GPL-3.0)** — see [LICENSE](LICENSE).
- All README screenshots use **CC-BY** open-license Blender Foundation films (*Big Buck Bunny*, *Sintel*, *Tears of Steel*, *Elephants Dream*, and *Cosmos Laundromat*).
- Full version history is maintained in [CHANGELOG.md](CHANGELOG.md).
