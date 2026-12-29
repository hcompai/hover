"""Shows page.html in Playwright's Chromium, full screen, then writes the screen centre of each element with an id.

Usage: chromium.py <centres file>. Runs until killed. Lines of the file: `<id> <x> <y>`.
"""

import sys
import time
from pathlib import Path

from playwright.sync_api import sync_playwright

PAGE = Path(__file__).with_name("page.html").resolve()
CENTRES = """() => {
  const out = [];
  const add = (el, dx, dy) => {
    const r = el.getBoundingClientRect();
    out.push(`${el.id} ${Math.round(dx + r.x + r.width / 2)} ${Math.round(dy + r.y + r.height / 2)}`);
  };
  const dx = window.screenX + (window.outerWidth - window.innerWidth), dy = window.screenY + (window.outerHeight - window.innerHeight);
  for (const el of document.querySelectorAll('[id]')) add(el, dx, dy);
  const frame = document.getElementById('frame'), f = frame.getBoundingClientRect();
  for (const el of frame.contentDocument.querySelectorAll('[id]')) add(el, dx + f.x + frame.clientLeft, dy + f.y + frame.clientTop);
  return out.join('\\n') + '\\n';
}"""


def main() -> None:
    started = time.monotonic()
    with sync_playwright() as p:
        browser = p.chromium.launch(headless=False, args=["--force-renderer-accessibility"])
        page = browser.new_page(no_viewport=True)
        cdp = page.context.new_cdp_session(page)
        window = cdp.send("Browser.getWindowForTarget")["windowId"]
        cdp.send("Browser.setWindowBounds", {"windowId": window, "bounds": {"windowState": "fullscreen"}})
        page.goto(PAGE.as_uri())
        page.wait_for_function("window.innerHeight === screen.height")
        page.wait_for_function("document.getElementById('frame').contentDocument.getElementById('inner') !== null")
        Path(sys.argv[1]).write_text(page.evaluate(CENTRES))
        print(f"page shown after {time.monotonic() - started:.2f} s", flush=True)
        while True:
            page.wait_for_timeout(60_000)


if __name__ == "__main__":
    main()
