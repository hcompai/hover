# Engine

The connection from an iPhone app to the developer services of the iPhone it runs on: pairing, screenshots, touches, keys.

Copied from [skydive-ios](https://github.com/JuanQuenga/skydive-ios) (Apache 2.0) at the commit in `UPSTREAM`. See `LICENSE`, `NOTICE`,
`THIRD_PARTY_NOTICES.md` and `Licenses/`. Its app, its documentation and the tests of that app are left out.

Changed for Hover:

- `Scripts/enable-quick-launch.py` and `Patches/quick-launch.rs`: opens an app, or an address in an app, without touching the screen.
- `Scripts/hover-jpeg.py`: screenshots travel as JPEG.
- `Runtime/Sources/CellUseRuntime/ConnectionDiagnostics.swift`: the steps of the connection can be read by the app.
