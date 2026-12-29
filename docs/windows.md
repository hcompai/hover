# Hover on Windows

[Hover](../README.md) · [Developing](development.md)

Hover runs on Windows 10 (2004 and later) and Windows 11, on x64 and ARM PCs. It is the same agent as on the Mac: the code in
`Sources/DiveKit` and the orb in `Sources/Hover/Orb` are shared.

## Use it

| Keys | What they do |
| --- | --- |
| Ctrl+Win+H | Start or stop listening |
| Ctrl+Win+J | Type a request |
| Ctrl+Shift+. | Stop the task, while there is one. Esc twice does too |

Right-click the orb, or Hover's icon next to the clock, for the menu. Settings has all of it under **Advanced**.

What differs from the Mac:

- Windows asks only about the microphone. It has no switch for seeing the screen or for the mouse and the keyboard.
- Hover works with the rights of your account. Windows keeps it out of programs started as administrator and of its own
  permission prompts: Hover says so, and you do that part.
- Hover does not [work in the background](usage.md#working-in-the-background): it says so when you ask for it, and leaves the screen alone.
- Spreadsheet commands use Excel, and file commands use File Explorer.
- Hover does not keep the PC awake while it waits for something on the screen.
- ElevenLabs takes an API key; there is no browser sign-in.
- The voice model runs on the processor with ONNX Runtime, and downloads 660 MB.
- The orb is opaque: Liquid Glass belongs to macOS 26.

## How it is built

The shared code imports Apple's frameworks. On Windows, `Sources/Windows/Apple` gives it modules with the same names, which all come
from one, `Sources/Windows/MacCompat`:

| Folder | What it holds |
| --- | --- |
| `Sources/Windows/MacCompat` | Apple's types and functions that Hover uses, over Win32: Accessibility over UI Automation, events over `SendInput` and low-level hooks, ScreenCaptureKit, views and windows |
| `Sources/Windows/CHoverWin` | What needs C++: UI Automation, WASAPI, WinHTTP, Direct2D, the Office and shell objects, the voice models, signatures |
| `Sources/Windows/HoverSandbox` | A separate program without any right, where the tools Holo writes run |
| `Sources/DiveKit/Windows`, `Sources/Hover/Windows` | What replaces a Mac file: listed under `exclude` in `Package.swift` |

`Package.swift` picks the Windows targets when it runs on Windows. The self-tests are the same on both.

### Rules

- **Windows of Hover's own are never in a screenshot** (`WDA_EXCLUDEFROMCAPTURE`), nor are the hidden apps, sites and private windows. A
  window that cannot be read is treated as hidden.
- **Hover knows its own hand.** Each event it sends carries `InputDriver.tag`. Windows gives back 32 bits of it.
- **Secrets** are sealed with DPAPI for the user's account. The Vault only opens for `Hover.exe`.
- **Tools that Holo writes** run in an AppContainer with no capability, inside a job that forbids other processes.

## Build it

You need Swift 6.4, Visual Studio 2022 or its Build Tools with the C++ tools for your processor, and a Windows SDK (22621 or later).

```powershell
scripts\windows\deps.ps1                    # fetches QuickJS and ONNX Runtime, checked against their checksums
swift build --product SelfTest; .build\debug\SelfTest.exe
scripts\windows\build.ps1                   # build\windows\<arch>\Hover, ready to run
scripts\windows\installer.ps1               # build\windows\Hover-Setup-<arch>.exe, with Inno Setup 6
```

`build.ps1 -Arch x64` also works on an ARM PC. The debug build shows Hover in screenshots when `HOVER_SEEN` is set,
and hears `HOVER_MIC=recording.wav` (16 kHz mono) instead of the microphone. `SelfTest --weigh` measures the memory and the handles each part keeps.
`Tests/Windows/CompatCheck` checks the layer itself on a real desktop.

## Release it

Hover installs an update only when its installer carries the same signature as the Hover that is running, and a newer version. A build
that is not signed has no updates.

1. Set `HOVER_SIGN` to the command that signs a file, given last. The certificate stays in the store of the PC or in a signing service.
2. Run `build.ps1` and `installer.ps1` for x64 and arm64, then `feed.ps1 -Tag v0.2.0`.
3. Add both installers and `windows.json` to the GitHub release. Hover reads `windows.json` in the latest release, once a day.

The installer is for one user and needs no administrator. Uninstalling deletes Hover's keys, settings, logs and voice model.
