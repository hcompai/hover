# Building CHoverWin on Linux

Plain C11 (`-std=c11`), every `.c` file of this folder; headers in `include/` (shared with Windows, module `CHoverWin`). Built and
tested on Ubuntu 24.04 with gcc 13 and Swift's clang, `-Wall -Wextra` without a warning.

## Packages (apt)

Build: `libcurl4-openssl-dev libjpeg-turbo8-dev libpng-dev libwebp-dev libx11-dev libxfixes-dev libxcomposite-dev libfreetype-dev
libfontconfig-dev libtesseract-dev`

Run: `tesseract-ocr-eng` (plus `tesseract-ocr-fra`, `-deu`… for other OCR languages), a sans-serif font (`fonts-dejavu-core`),
and an X server with XFixes and Composite (Xvfb has both).

Tests only: `xvfb xclip python3`.

## Flags

- C flags: `-I/usr/include/freetype2` (FreeType's headers need it); nothing else. The sources define `_GNU_SOURCE` themselves where
  they need it.
- Link: `-lcurl -ljpeg -lpng16 -lwebp -lX11 -lXfixes -lXcomposite -lfreetype -lfontconfig -ltesseract -lpthread -lm`
- pkg-config, equivalently: `libcurl libjpeg libpng libwebp x11 xfixes xcomposite freetype2 fontconfig tesseract`

In Package.swift, for example:

```swift
.target(
    name: "CHoverWin", path: "Sources/Linux/CHoverWin", exclude: ["test", "BUILD.md", "NOTES.md"],
    cSettings: [.unsafeFlags(["-std=c11", "-I/usr/include/freetype2"])],
    linkerSettings: ["curl", "jpeg", "png16", "webp", "X11", "Xfixes", "Xcomposite", "freetype", "fontconfig", "tesseract", "pthread", "m"]
        .map { .linkedLibrary($0) })
```

## Tests

`cd test && make && ./run.sh` (or `make check`); `make CC=clang` for clang. They build with `-fsanitize=address,undefined`, start
Xvfb on `:62` when it is not running (`DISPLAY_TEST` picks another), and need network for nothing.

## ax

`ax_atspi.c` implements `ax.h` over AT-SPI (libatspi) and xcb.

- Build packages: `libatspi2.0-dev libxcb1-dev`. Run: `at-spi2-core` (bus launcher and registry) and `dbus-x11`; start the session
  with `../scripts/a11y-session.sh <display>` (see NOTES.md, "ax").
- C flags: `$(pkg-config --cflags atspi-2 gobject-2.0 xcb)`, that is `-I/usr/include/at-spi-2.0 -I/usr/include/dbus-1.0
  -I/usr/lib/x86_64-linux-gnu/dbus-1.0/include -I/usr/include/glib-2.0 -I/usr/lib/x86_64-linux-gnu/glib-2.0/include`. Fine with
  `-std=c11` (GLib's `g_autoptr` only needs a GNU-compatible compiler, as gcc and clang are).
- Link: `-latspi -lgobject-2.0 -lglib-2.0 -ldbus-1 -lxcb`; pkg-config: `atspi-2 gobject-2.0 xcb`.
- Package.swift: add those include paths to `unsafeFlags` and `"atspi", "gobject-2.0", "glib-2.0", "dbus-1", "xcb"` to the linked
  libraries.
- Test: `test/ax/run-tests.sh [display]` (default `:61`) builds `ax_test`, starts Xvfb, openbox, the accessibility session and
  Playwright's Chromium on `test/ax/page.html`, then runs the checks; needs `xvfb openbox xdotool x11-utils` and Playwright in
  `~/pw` (`PLAYWRIGHT_PYTHON` picks another interpreter). `test/ax/dump_tree.py` prints the AT-SPI tree (system `python3-pyatspi`).
