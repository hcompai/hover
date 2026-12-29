# CHoverWin on Linux: notes for the Swift side

Same module name and headers as Windows (`include` links to `../../Windows/CHoverWin/include`); build flags in `BUILD.md`.

## `wchar_t` is 32 bits on Linux

`http.h` and `image.h` use `wchar_t`. On Windows it is UTF-16; on Linux it is a 4-byte UTF-32 code point, and this library reads and
writes it as such: `HVHttpRequest.host/path/method/headers`, `HVHttpHead.headers`, `hv_image_text`'s text, `hv_ocr`'s languages and
`HVWord.text` (up to 255 code points, then 0). Swift imports Linux `wchar_t` as a 32-bit type, so the Windows callers'
`withCString(encodedAs: UTF16.self)` and `String(decodingCString:as: UTF16.self)` on those must become their UTF-32 forms. Everything
typed `uint16_t` stays UTF-16, as on Windows.

The only header change: `http.h` and `image.h` include `<stddef.h>` under `#ifdef __linux__`, since C defines no `wchar_t` without it.

## Handles and memory

- Window handles (`int64_t window`, `hwnd`) are X11 window ids on `$DISPLAY`.
- `hv_free` (declared in `ax.h`, defined with it) and `hv_image_free` are both `free()`.

## X connections and errors

Each part opens its own connections to `$DISPLAY` lazily (capture: 1, clipboard: 2), after `XInitThreads()` (libX11 1.8 also calls it
by itself). Errors raised by these connections' requests (a window closed while it was captured) are trapped; errors on any other
connection go on to the handler that was installed before the first call here. If the Swift side calls `XSetErrorHandler`, do it
before the first capture or clipboard call, or chain to the handler it replaces. Do not fork after a capture or clipboard call: the
child would share the connections.

## What each header does

| Header | Linux |
|---|---|
| `http.h` | libcurl. All exchanges run in one multi handle on one thread of the library's, which delivers each exchange's events in order, each body chunk as soon as curl has it (so a callback that blocks holds up every exchange: hand work off). The multi handle keeps connections, so calls to one host reuse one (HTTP/2 when the server offers it). Other threads only queue starts and cancellations and wake it. No redirects, no cookies, Accept-Encoding with transparent decompression, `User-Agent: Hover` unless given. curl's default `Accept`, `Content-Type` (for bodies) and `Expect` headers are removed when the caller gives none, as WinHTTP sends none. `timeout_ms` = longest time without progress (connect, send or receive); 0 or less: none. Proxies come from the usual environment variables; `direct` ignores them. Errors are mapped to the `HV_E_*` codes; others are 12004/12005. **WebSocket: not supported** (Ubuntu's libcurl 8.5 has no `ws` protocol): such an exchange ends at once with `HV_HTTP_DONE` 12006, then `HV_HTTP_FREE`; `hv_ws_send`/`hv_ws_close` do nothing. `HV_HTTP_SENT` is told when the body has been sent or the first byte of the answer arrives, whichever is first. |
| `image.h` | Decode JPEG (libjpeg-turbo, shrinking by 2/4/8 in the decoder when `side` allows), PNG, WebP and uncompressed 8-bit RGB(A) TIFF; encode JPEG (quality 0–1), PNG, uncompressed TIFF. Same size limits as Windows. `hv_image_scale`, `hv_image_gray`, `hv_image_changes`: the Windows algorithms, ported. `hv_image_text`: FreeType, in the font fontconfig picks for "Segoe UI"/sans-serif (DejaVu Sans on Ubuntu), so widths differ from Windows'. `hv_capture_desktop`: `XGetImage` of the root window, pointer from XFixes; outside the screen is black. `hv_capture_window`: `XGetImage` of the window; the first call redirects top-level windows through Composite (automatic, so the screen looks the same) so that a window under others still gives its own pixels. `hv_ocr`: see below. |
| `desk.h` | Clipboard = CLIPBOARD selection. Formats: `#13` (UTF-16, zero-ended) ↔ `UTF8_STRING`, `text/plain;charset=utf-8`, `STRING`, `TEXT`, `text/plain` (CRLF given as LF); `#1` ↔ the same text targets, as bytes; `PNG` ↔ `image/png`; `HTML Format` ↔ `text/html` (the HTML between StartHTML and EndHTML is given; HTML read from others comes back as is, without the Windows header, which Pasteboard.swift handles); `ExcludeClipboardContentFromMonitorProcessing` ↔ `x-kde-passwordManagerHint` (what KeePassXC sets); any other name ↔ the X target of that name; `#8`, `#15` and other numbered formats are kept for Hover but not offered to X. `hv_clip_put` after another program's copy starts a new clipboard (X cannot add to someone else's), as `hv_clip_clear` does. Reading follows INCR; giving does not (an item over the server's request size, 16 MB on Xvfb, is refused). The clipboard lives as long as the process, with no clipboard manager. `hv_clip_count` changes on each clear and put, and whenever XFixes reports another owner. `hv_watch_start`: a valid watch that never reports (the benchmarks have no user). `hv_camera`: 2, no camera. |
| `words.h` | `hv_languages`: scripts (Cyrillic → ru/uk, Greek, Arabic/Persian, Hebrew, Han → zh, kana → ja, Hangul → ko, Thai, Devanagari) count when they are a fifth of the letters; Latin text is scored on common words and distinctive letters of en, fr, de, es, it, pt, nl, and every language within half of the best score is given. |
| `canvas.h` | Stub: Hover draws nothing of its own (no overlay window, no menu, `hv_text_make`/`hv_picture_begin`/`hv_stage_make` fail). `hv_path_bounds` is real (tight bounds of lines and cubics); `hv_path_union`/`hv_path_widen` give an empty path; `hv_frame_wait` sleeps 1/60 s. |
| `audio.h`, `neural.h` | Stubs: no microphone (`HV_MIC_NONE`), no player, no voice, volume and mute -1, no VAD (NaN), no ASR (null, with a message). |
| `office.h` | Stub: strings given back are empty (never null), HRESULTs are E_NOTIMPL, `hv_app_open` -1. |
| `sandbox.h`, `trust.h`, `spoken.h` | Stubs: nothing starts, seals, signs or freezes (`hv_freeze` 0, so the updater refuses); screen-reader calls do nothing. |
| `ax.h` | AT-SPI: see "ax" below. |

## OCR

Tesseract 5 through its C API, page segmentation "auto". Languages: the first tag of the list Tesseract has data for (BCP-47 mapped to
Tesseract's names: en→eng, fr→fra, zh-Hant→chi_tra…), else English, as Windows reads with one language. Engines are kept per
language, one per call under way (at most 16), since starting one costs ~200 ms and a kept one reads a 420×120 crop in ~40 ms.
Pictures up to 1200×1200 are read at twice their size; words below confidence 30 are left out; `line` counts Tesseract's text lines.
Tesseract prints `ObjectCache` warnings when the process exits with engines alive: harmless.

## ax

`ax_atspi.c`: `ax.h` over AT-SPI (libatspi, synchronous D-Bus calls, no GLib main loop needed; one lock around libatspi, which is
not thread-safe) and xcb (window stacking, active window, `_NET_WM_PID`). Strings stay UTF-16 (`uint16_t`), as on Windows.

**Session.** Every process of a screen must share one accessibility bus: `eval "$(Sources/Linux/scripts/a11y-session.sh 61)"` starts
(once) a D-Bus session bus, `at-spi-bus-launcher`, `at-spi2-registryd` (started directly: its D-Bus activation passes
`--use-gnome-session`, which exits without GNOME) and sets `org.a11y.Status.IsEnabled`, then prints `DISPLAY`,
`DBUS_SESSION_BUS_ADDRESS`, `AT_SPI_BUS_ADDRESS` and `ACCESSIBILITY_ENABLED=1`. Start Chromium, Hover and Freefall with that
environment. Chromium needs `--force-renderer-accessibility` (with it the page tree is there ~0.5 s after launch, as soon as the page
shows); without the bus at launch it exposes nothing, and it does not pick a bus up later.

**Handles.** `hwnd` = X11 window id. Top-level frames (role frame/window/dialog whose parent is the application) are matched to the
client window of the same `_NET_WM_PID` with the most overlap; other elements have 0. `hv_ax_window` does the reverse. The parent of
a top-level frame is its application element (as on the Mac); the application has no parent.

**hv_ax_at.** The top viewable client window under the point (`_NET_CLIENT_LIST_STACKING`) → its application (by pid) → its frame →
`get_accessible_at_point` (screen coordinates). Chromium answers a hit test from a cache of its last one and corrects it
asynchronously, so the first answer at a new point can be a container or a hidden node: the result is moved up to a showing element
that holds the point, then down by children's extents (last child first). Text or an image inside a button, checkbox, radio, tab,
menu item, slider or text field gives the control (UIA hides those children); text inside a link stays text, as UIA gives it.
Without X, the active frame holding the point is used.

**hv_ax_focused.** The active X window's frame, then a Collection match on FOCUSED; the last match in tree order (Chromium leaves
FOCUSED on the document around a focused field). No focused element: the frame.

**Roles → UIA control types.** push/toggle button → Button; check box → CheckBox; combo box → ComboBox; entry, password text,
text, terminal → Edit; link → Hyperlink; image/icon/canvas → Image; list item → ListItem; list/list box → List; menu → Menu;
menu item (all kinds, including a select's options) → MenuItem; progress/level bar → ProgressBar; radio → RadioButton; scroll bar,
slider, spin button, status bar, page tab list (Tab), page tab (TabItem), tool bar, tool tip, tree, tree item, separator: their UIA
type; static/label/caption → Text; table → Table (DataGrid for ARIA grid/treegrid); row and cell → DataItem; headers → HeaderItem;
documents → Document; top-level frame/window/dialog → Window, nested ones and panes, iframes, application → Pane; heading,
paragraph, section, landmarks, forms and other containers → Group; anything else → Custom.

**Other fields.** `aria_role`: first word of `xml-roles`, else heading/document/dialog/alertdialog/searchbox as Chromium's UIA gives
them. `aria_properties`: `checked`, `expanded`, `selected`, `multiline`, `readonly`, `required`, `disabled`, `level` from states and
attributes, `;`-separated. `automation_id`: AT-SPI accessible id, else the DOM `id` attribute. `class_name`: the `class` attribute
(DOM classes; Views class names for Chromium's own UI). `help`: description, else placeholder. `offscreen` = not SHOWING;
`password` = role password text or `text-input-type=password`; `dialog` = dialog/alert role or ARIA dialog.

**Patterns.** Invoke: default action press/click/jump/activate, not on text fields or toggles. Toggle: check box, toggle button,
check menu item or CHECKABLE (not radios). Select: SELECTABLE, radios. Expand: EXPANDABLE. Value: EditableText, text fields,
documents (value = address, from the document's `URI`/`DocURL`), combo boxes (value = the selected option); read-only unless
EDITABLE. Range: the Value interface outside text fields. Text: text fields, documents, editable text. ScrollItem: any element with a
Component. LegacyAction: any default action but `doDefault`/`showContextMenu`. Window/Modal: top-level frames.

**Deviations from Windows.**
- `hv_ax_set_value` on a text field: Chromium has no EditableText, so the field is focused, its text selected and the new text
  typed through AT-SPI's key synthesis (XTest), only when the field's window is the active one (else HV_NONE); the call returns once
  the field reads the new text (else HV_UNREADABLE). It moves the focus, which UIA's SetValue does not. Sliders take a number.
- `hv_ax_focus` and `hv_ax_select` wait (up to the timeout) until Chromium reports the focus or selection, as it applies them
  asynchronously; pressing does not wait.
- Link values (their URL) are not given: Value is not offered on links.
- Statuses: libatspi keeps only the D-Bus error message: "object … does not exist", an unknown bus name or a disconnection →
  HV_GONE; an unknown method → HV_NONE; anything else, including timeouts → HV_UNREADABLE. A call to a hung application can take
  up to twice `hv_ax_timeout` (libatspi pings the application after a timeout). No bus at `hv_ax_start` → false, and every call is
  HV_UNREADABLE.
- libatspi's property cache is turned off (only interfaces are cached): its updates come from events we do not run a loop for.

## From the Swift side

- Swift follows the UTF-32 `wchar_t` above: MacCompat converts at its calls into `http.h` and `image.h` under `#if os(Linux)`
  (`MacCompat/Linux/WideText.swift`).
- MacCompat keeps its own X connection (input, windows, EWMH) and installs an error handler that ignores errors the first time it
  touches X. `hover-run` touches X first thing, before any capture or clipboard call, so this library's handler chains to it.
- `HVInfo.hwnd` and `hv_ax_window(int64_t)` carry X11 window ids; `HiddenWindows` does not need them on Linux.
- `hv_watch_start` is not called on Linux: XTest input carries no mark, so Hover would take its own clicks for the user's.
