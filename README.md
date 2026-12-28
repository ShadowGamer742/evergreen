# Shadow

Installs IPAs on your own iPhone and refreshes them before the 7 days run out. iOS 27, no computer.

**Status: 0.4, early.** Setup and sign-in have worked on one iPhone. The LiveContainer handover is new and untested on a device.

## Build it
Push to `main`. GitHub Actions builds the IPA and puts it under Releases, with screenshots in a separate prerelease. Install the IPA with Sideloadly or SideStore, using the same Apple ID you'll use in Shadow.

## Set it up
Open Shadow > Setup and go top to bottom: WireGuard tunnel, pairing, Apple ID, daily Shortcuts automation.

## How it works
- **Tunnel:** the WireGuard app sends packets for 10.7.0.1 to Shadow on 127.0.0.1, which swaps the addresses and sends them back. Only Shadow answers, so it must be running.
- **Pairing:** iOS 27 pairs the phone with itself.
- **Install:** signs the IPA with your Apple ID's free certificate and uploads it through the tunnel.
- **Refresh:** installs a new 7-day profile. Reinstalls from the saved IPA only when that isn't enough.
- **Library:** unlimited apps inside Shadow, run by [LiveContainer](https://github.com/LiveContainer/LiveContainer)'s engine. `container/build.sh` checks out the commit in `container/COMMIT`, applies `container/patch.py`, and adds Shadow's screens as a framework.

## Limits
- Free Apple IDs: 3 apps including Shadow, 10 app IDs a week, 7 days each.
- Refreshing needs Wi-Fi, WireGuard on, and the phone unlocked once since restart.
- Since late December 2026 Apple refuses sign-ins that carry no serial number (error -29004). Shadow sends the placeholder C02000000000, as isideload does. It doesn't retry with new identities.

## Layout
`core/` engine (Rust) · `App/` iPhone app (SwiftUI) · `vendor/isideload/` Apple sign-in and signing

Run `core/bridge.sh` after changing the engine's exported functions, even just their comments. The app won't open if the two don't match.

## Credits
isideload (MIT, nab138, two changes: sign-in requests carry the app's name, and the serial number from its 1.0.1), idevice (MIT, jkcoxson), boringtun (BSD-3-Clause, Cloudflare), UniFFI (MPL-2.0, Mozilla). Shadow's own code is MIT (LICENSES/Shadow-MIT.txt). The combined app contains LiveContainer, so as a whole it's AGPL-3.0 (LICENSE).

Shadow used to be called Evergreen. The old name is still used inside (bundle ID, Keychain, certificate name) so updates keep your setup.
