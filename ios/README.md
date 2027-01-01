# Hover for iPhone (experimental)

Say what you want, and Hover does it on the iPhone itself, in the apps, while you use it. The Dynamic Island shows what it does and asks before
anything that sends, pays, deletes or changes a security setting.

Not a release: it has been tried mostly in the simulator, and it cannot go on the App Store as it is.

## How it works

- `App/`: the app, its Live Activity, and the bench for the simulator.
- `Shared/`: the brain. `iOS/` is the phone's part (the loop, the gestures, the shortcuts, the keyboard, the local tunnel). `DiveKit/` is made from
  `Sources/DiveKit` by `sync.py`: the Holo client, the risk judge and the listening are those of Hover for Mac. `BASE` is
  the commit it is taken from, the one this was tested with: `main` has moved since, and needs a few changes in `sync.py`.
- `Engine/`: the connection to the phone's developer services, from skydive-ios.

iOS lets an app control only a phone it reaches from outside. `Shared/iOS/Mirror.swift` is a WireGuard peer inside Hover that sends the packets
back to the phone: with the WireGuard app on it, nothing leaves the phone. With a paid Apple team, the tunnel could be in Hover itself.

Reminders, events, contacts, alarms, timers, routes and web pages go through their own API or address. The rest is done on the screen.

## Build

Needs Xcode 27, iOS 27, `xcodegen`, and Rust 1.95.0 through `rustup`.

```bash
cd ios
cp Engine/Config/Local.xcconfig.example Engine/Config/Local.xcconfig   # your identifier and team
python3 Shared/sync.py
python3 Engine/Scripts/bootstrap.py
(cd Engine && RUSTUP_TOOLCHAIN=1.95.0 bash Scripts/build-glide-pairing.sh)
(cd App && xcodegen generate && ./build.sh phone)
```

On the phone: Developer Mode on, then in Hover sign in with H, set up the local VPN (WireGuard), pair, and teach it the keyboard.

## Check

```bash
(cd Shared && swift run PhoneCheck)      # the loop and its rules, without a phone or a key
(cd App && ./build.sh sim && ./benchall.sh)   # the real app and Holo on a simulated iPhone
(cd App && ./bench.sh ask "Turn on dark mode")
(cd App && ./suite.sh out < requests.txt)     # look at the pictures: a "Done" proves nothing
```

## Known limits

- The simulator has no WhatsApp, Spotify, Clock or Google Maps app. Voice, the local tunnel and those apps still have to be tried on a phone.
- 9 to 40 seconds a request in the simulator, all apps closed.
- It sometimes asks for a yes it does not need.
