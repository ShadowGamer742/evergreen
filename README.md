# Evergreen

Installs IPAs on your own iPhone and refreshes them before the 7 days run out. iOS 27, no computer.

**Status: 0.1, never run on a real iPhone.** The engine is compiled and its tunnel is tested on Linux. The iOS build, pairing, Apple sign-in and installs are untested.

## Build it from your phone
1. On github.com make a new **public** repository (Mac builds are free there).
2. Add file > Upload files > `Evergreen.zip`. Commit.
3. Add file > Create new file. Name it `.github/workflows/build.yml`, paste in `build.yml`, commit.
4. The build starts under **Actions**. When it's green, `Evergreen.ipa` is under **Releases**.
5. Install it with SideInstaller or SideStore, using the same Apple ID you'll use in Evergreen. (With another one, Evergreen can't refresh itself.)

## Set it up
Open Evergreen > Setup and go top to bottom: WireGuard tunnel, pairing, Apple ID, daily Shortcuts automation.

## How it works
- **Tunnel:** the WireGuard app sends packets for 10.7.0.1 to Evergreen on 127.0.0.1, which swaps the addresses and sends them back. Only Evergreen answers, so it must be running.
- **Pairing:** iOS 27 pairs the phone with itself.
- **Install:** signs the IPA with your Apple ID's free certificate and uploads it through the tunnel.
- **Refresh:** installs a new 7-day profile. Reinstalls from the saved IPA only when that isn't enough.

## Limits
- Free Apple IDs: 3 apps including Evergreen, 10 app IDs a week, 7 days each.
- Refreshing needs Wi-Fi, WireGuard on, and the phone unlocked once since restart.
- Since late December 2026 Apple refuses sign-ins that carry no serial number (error -29004). Evergreen sends the placeholder C02000000000, as isideload does. It doesn't retry with new identities.

## Layout
`core/` engine (Rust) · `App/` iPhone app (SwiftUI) · `vendor/isideload/` Apple sign-in and signing

Rebuild `App/Bridge` and `App/FFI` after changing the engine's exported functions:
`cargo run --features bindgen --bin uniffi-bindgen -- generate --library target/debug/libevergreen_core.so --language swift --out-dir out`

## Credits
isideload (MIT, nab138, two changes: sign-in requests carry the app's name, and the serial number from its 1.0.1), idevice (MIT, jkcoxson), boringtun (BSD-3-Clause, Cloudflare), UniFFI (MPL-2.0, Mozilla). Evergreen's own code is MIT.
