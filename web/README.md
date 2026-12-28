# Cracker Web (WebAssembly)

## Build
```bash
flutter build web --release --wasm
```
Flutter's `flutter_bootstrap.js` automatically loads the `dart2wasm` bundle on compatible browsers and falls back to `dart2js` on older browsers.

## Required Hosting Headers (Multi-Threaded Wasm)
To enable `SharedArrayBuffer` for multi-threaded Wasm rendering/workers (including `sqlite3.wasm` and any future lazy-loaded web-only Wasm decoders), serve `build/web` with:

```http
Cross-Origin-Opener-Policy: same-origin
Cross-Origin-Embedder-Policy: require-corp
```

- `web/_headers` is included for static hosts like Cloudflare Pages and Netlify.
- On **Nginx**, add:
  ```nginx
  add_header Cross-Origin-Opener-Policy "same-origin" always;
  add_header Cross-Origin-Embedder-Policy "require-corp" always;
  ```
- On **Caddy**, add:
  ```caddyfile
  header {
      Cross-Origin-Opener-Policy "same-origin"
      Cross-Origin-Embedder-Policy "require-corp"
  }
  ```

## Playback & Platform Scope
- Wasm is strictly **Web-only** (`kIsWeb` / conditional `if (dart.library.js_interop)`).
- Primary Web playback uses native browser `<video>` / HLS / Jellyfin direct-play & server transcoding.
- Native Android (`VideoPlayerActivity.kt` / ExoPlayer), iOS, Windows, macOS, and Linux builds do **not** pull in Wasm or `package:web`.
