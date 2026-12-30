import functools
import http.server
import os
import pathlib
import shutil
import socketserver
import threading
import time
from playwright.sync_api import sync_playwright

ROOT = pathlib.Path(__file__).resolve().parents[2]
BUILD_WEB = ROOT / "build" / "web"
FIXTURES = ROOT / "test" / "screenshots" / "fixtures"
OUT_DIR = ROOT / "docs" / "screenshots"

WEB_PLAYER_HTML = """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Big Buck Bunny (2008) — Cracker Receiver</title>
<style>
*{box-sizing:border-box;margin:0;padding:0}
html,body{background:#000;color:#fff;font-family:system-ui,-apple-system,sans-serif;height:100%;overflow:hidden}
#wrap{display:flex;flex-direction:column;height:100%}
#bar{display:flex;align-items:center;gap:12px;padding:10px 16px;background:#0b0b0b;border-bottom:1px solid #222;font-size:13px}
#title{flex:1;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;font-weight:600}
#url{font-family:monospace;font-size:12px;color:#9ca3af;background:#161616;padding:3px 8px;border-radius:6px;border:1px solid #2a2a2a}
#status{font-size:12px;color:#4ade80;font-weight:500}
button{background:#1f1f1f;color:#fff;border:1px solid #333;border-radius:6px;padding:5px 10px;font-size:12px;cursor:pointer}
#stage{position:relative;flex:1;background:#000;display:flex;align-items:center;justify-content:center;overflow:hidden}
#poster{width:100%;height:100%;object-fit:contain;opacity:0.92}
#controls{position:absolute;left:0;right:0;bottom:0;padding:14px 18px;background:linear-gradient(transparent,rgba(0,0,0,0.88));display:flex;align-items:center;gap:14px;font-size:13px}
#progress{flex:1;height:5px;background:rgba(255,255,255,0.22);border-radius:999px;overflow:hidden}
#progress-fill{width:42%;height:100%;background:#4ade80}
#hint{font-size:12px;color:rgba(255,255,255,0.65)}
</style>
</head>
<body>
<div id="wrap">
  <div id="bar">
    <span id="title">Big Buck Bunny (2008)</span>
    <span id="url">http://cracker.local</span>
    <span id="status">Connected to phone</span>
    <button type="button">Fullscreen</button>
  </div>
  <div id="stage">
    <img id="poster" src="fixtures/big_buck_bunny.jpg" alt="Big Buck Bunny">
    <div id="controls">
      <span>&#9646;&#9646;</span>
      <span>04:12 / 09:56</span>
      <div id="progress"><div id="progress-fill"></div></div>
      <span id="hint">Audio &amp; Subtitles controlled from phone</span>
    </div>
  </div>
</div>
</body>
</html>
"""


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, format, *args):
        pass


def main():
    assert BUILD_WEB.is_dir(), f"Missing {BUILD_WEB}; run flutter build web first"
    dest_fixtures = BUILD_WEB / "fixtures"
    if dest_fixtures.exists():
        shutil.rmtree(dest_fixtures)
    shutil.copytree(FIXTURES, dest_fixtures)
    (BUILD_WEB / "web_player.html").write_text(WEB_PLAYER_HTML, encoding="utf-8")
    OUT_DIR.mkdir(parents=True, exist_ok=True)

    handler = functools.partial(QuietHandler, directory=str(BUILD_WEB))
    httpd = socketserver.ThreadingTCPServer(("127.0.0.1", 0), handler)
    port = httpd.server_address[1]
    thread = threading.Thread(target=httpd.serve_forever, daemon=True)
    thread.start()
    base_url = f"http://127.0.0.1:{port}"
    print(f"Serving {BUILD_WEB} at {base_url}")

    try:
        with sync_playwright() as p:
            browser = p.chromium.launch(
                executable_path="/usr/bin/google-chrome",
                headless=True,
                args=[
                    "--no-sandbox",
                    "--disable-dev-shm-usage",
                    "--use-gl=angle",
                    "--use-angle=swiftshader",
                ],
            )

            mobile_ctx = browser.new_context(
                viewport={"width": 390, "height": 844},
                device_scale_factor=2,
            )
            page = mobile_ctx.new_page()
            for name in ["home", "cast_sheet", "dark_remote", "admin_panel"]:
                url = f"{base_url}/?screen={name}"
                print(f"Capturing {name}.png from {url} ...")
                page.goto(url, wait_until="networkidle", timeout=60000)
                page.evaluate("() => document.fonts.ready")
                # Wait for Flutter web to render first frame and decode images
                page.wait_for_timeout(3500)
                out_path = OUT_DIR / f"{name}.png"
                page.screenshot(path=str(out_path))
                print(f"  Saved {out_path} ({out_path.stat().st_size} bytes)")
            mobile_ctx.close()

            desktop_ctx = browser.new_context(
                viewport={"width": 1280, "height": 720},
                device_scale_factor=2,
            )
            dpage = desktop_ctx.new_page()
            url = f"{base_url}/web_player.html"
            print(f"Capturing web_player.png from {url} ...")
            dpage.goto(url, wait_until="networkidle", timeout=30000)
            dpage.evaluate("() => document.fonts.ready")
            dpage.wait_for_timeout(1000)
            out_path = OUT_DIR / "web_player.png"
            dpage.screenshot(path=str(out_path))
            print(f"  Saved {out_path} ({out_path.stat().st_size} bytes)")
            desktop_ctx.close()

            browser.close()
    finally:
        httpd.shutdown()
        httpd.server_close()


if __name__ == "__main__":
    main()
