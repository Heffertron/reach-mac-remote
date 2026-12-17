# Reach

See and control a Mac from an iPhone Duo, on the same Wi-Fi or away from home over [Tailscale](https://tailscale.com).

There are two apps:

- **Reach**, for iPhone Duo, with widgets, controls, Siri actions and a share sheet extension. It also runs on other iPhones and iPads with iOS 26 or later, but it's best on an iPhone Duo.
- **Reach Companion**, for the Mac. It lives in the menu bar and shares the screen.

I made it for myself. It's free, and it comes as it is. There's more about it, and the other apps I make, at [hefferapps.com/reach](https://www.hefferapps.com/reach).

![An iPhone Duo folded like a laptop, with a Mac's screen on the upright half and a Mac keyboard on the flat half](docs/folded.webp)

## Getting it

**On the Mac:** download Reach Companion from [the latest release](../../releases/latest), open the disk image and drag the app to Applications. It needs a Mac with Apple silicon and macOS 26 or later, and it's notarised by Apple. It doesn't update itself, so look here for new versions.

**On the iPhone Duo:** Reach isn't on the App Store, so you build it yourself with Xcode. See [Building the iPhone Duo app](#building-the-iphone-duo-app).

## What it does

- **Mirrors the Mac's screen**, at the Mac's own resolution or reshaped to fill the iPhone Duo with bigger text. It can also add an extra display just for the iPhone Duo.
- **Trackpad and gestures**, or tap right on the picture.
- **A full Mac keyboard**, in the Mac's own layout, or the iOS one. It opens by itself when you click in a text field.
- **A toolbar** with a Mac Apps shortcut, buttons for the app in front, and any shortcut or menu command you add.
- **Sound both ways:** hear the Mac, dictate to it, or let Mac apps use the iPhone Duo as a microphone.
- **Copy and paste** between the two, and send photos, videos and files to the Mac.
- **Lock, unlock with Face ID, sleep and wake**, from the app, widgets, Control Center or Siri.

![Reach on three open iPhone Duos: opening an app from a list of Mac apps, searching the menus of the app in front and choosing larger text for the Mac's desktop](docs/controls.webp)

![Two open iPhone Duos, one upright and one on its side, each showing a Mac's screen above a trackpad](docs/open.webp)

### Folding it

Reach follows the fold: half-folded, the Mac is on the upright half and the controls are on the flat one.

![Two iPhone Duos folded like laptops. One shows its outer screen as a silver Mac lid, and the other shows a Mac's screen above a Mac keyboard](docs/front-back.webp)

The outer screen can also look like the lid of a Mac, with 21 to choose from, going back to 1992.

![An iPhone Duo folded like a laptop, seen from behind. Its outer screen looks like a silver Mac lid with a glowing Apple logo](docs/lid.webp)

![The 21 lids: Silver, Space Black, Midnight, Starlight, Sky Blue, Blush, Citrus, Indigo, Space Grey, Gold, Rose Gold, iBook Tangerine, iBook Blueberry, iBook Graphite, iBook Indigo, iBook Key Lime, PowerBook Duo, PowerBook G3, PowerBook G4, White MacBook and Black MacBook](docs/lids.webp)

The lid shows in two ways, both on by default and both needing iOS 27.1:

- **Folded like a laptop.** iOS only lets an app use both screens while a camera is running, so Reach runs a rear one at a low rate and throws every frame away.
- **Closed.** Reach moves to the outer screen by itself, so this needs no camera. A logo that lights up goes dark, and pulses while the iPhone Duo is charging. Like a closed laptop, it can't be used until it's opened: the video pauses and the iPhone Duo can lock as usual. **Settings › iPhone Duo › Use Reach When Closed** shows Reach's controls there instead.

![Two closed iPhone Duos with silver lids. The logo is dark on one, and lit on the other while it charges](docs/closed.webp)

## Setting up

1. Open **Reach Companion** on the Mac and allow Screen Recording and Accessibility.
2. Open **Reach** on the iPhone Duo, tap **Scan Code**, and point it at the code on the Mac. Both need to be on the same Wi-Fi this first time.

To use it away from home, turn on Tailscale on both, signed in to the same account, then connect once on the home Wi-Fi so Reach learns the Mac's Tailscale address. **Settings › your Mac › Check Connection** shows what's working.

## Building the iPhone Duo app

You need a Mac with Xcode 27.2 or later, and an Apple account. A free one works, but Apple makes apps built with it [stop opening after 7 days](https://developer.apple.com/support/compare-memberships/), until you build them again. With a paid developer account they last a year.

1. Download this repo: **Code › Download ZIP**, or `git clone`.
2. In Xcode, open **Settings › Accounts** and sign in with your Apple account.
3. Open `Config/Signing.xcconfig`. Put your team ID after `REACH_TEAM =`, and change `REACH_ID` to something of your own, such as `com.yourname.reach`.
4. Open `Reach.xcodeproj`, choose the **Reach** scheme and your iPhone Duo at the top, and press Run. The iPhone Duo asks you to turn on Developer Mode the first time.
5. With a free account, also trust yourself on the iPhone Duo, in **Settings › General › VPN & Device Management**.

## Building the Mac app

Set up `Config/Signing.xcconfig` as above, build the **Reach Companion** scheme, and copy the app to `/Applications`. `Tools/release.sh` makes the notarised disk image, which needs a paid developer account.

## Folders

| Folder | What's in it |
|---|---|
| `Phone` | The iPhone Duo app. |
| `Companion` | The Mac app. |
| `Shared` | Messages, the encrypted link, pairing, key maps, video and audio formats. Used by both. |
| `PhoneShared` | Paired Macs, finding the Mac, quick commands and Siri actions. Used by the app, widgets and share sheet. |
| `Widgets`, `Share` | The widgets and controls, and the share sheet extension. |
| `Microphone` | `ReachMicrophone.driver`, the audio driver that lets Mac apps use the phone's microphone. Written in C. |
| `Config` | Signing, Info.plists and entitlements. |
| `Tools` | Tests that run on the Mac without opening the apps, and the release script. |

## Tests

| Script | What it checks |
|---|---|
| `Tools/test-phone.sh` | Gestures, zoom, layouts and the keyboard. |
| `Tools/test-session.sh` | The phone's side of a connection, against the real Mac server. |
| `Tools/test-host.sh` | The Mac server. Its video check is about speed, so it can fail on a busy Mac. |
| `Tools/test-display.sh` | Mirroring at the phone's size, on made-up screens. |
| `Tools/test-microphone.sh` | The audio driver. |

None of them moves the pointer, types, or wakes the screen.

## Security and privacy

- The iPhone Duo and Mac talk directly to each other. There's no account, no server of mine, no analytics and no ads.
- The connection is TLS 1.2 with a 256-bit key from the pairing code. **Anyone with that code can see and control the Mac, so keep it private.** All your devices share the one key: **Reset Pairing** on the Mac locks every one of them out until it's paired again.
- The Mac refuses connections from public internet addresses, so never forward a port to it. Use Tailscale instead.
- While an iPhone Duo is connected, whatever you copy on the Mac is sent to it, apart from what password managers mark as private.
- If you save the Mac's password for unlocking, it stays in the iPhone Duo's keychain, behind Face ID or Touch ID.
- Screen Recording and Accessibility are powerful permissions. Nobody outside has checked this code, so read it first if you're unsure.

## Known limits

- The Mac app uses private macOS calls for the extra display, Mission Control and locking, so a macOS update could break those. It also means it can't go on the Mac App Store.
- An iPhone Duo can only run one VPN at a time, so another VPN turns Tailscale off.
- Waking the Mac only works reliably on the same network.

## Licence and changes

You can use, copy and change Reach for anything that isn't commercial, under the [PolyForm Noncommercial License](LICENSE.md). You can't sell it.

This repo is read-only: I'm not taking pull requests or issues, but you're welcome to make your own version.

Reach isn't made, approved or supported by Apple or Tailscale. Apple, the Apple logo, Mac, iPhone and iPad are trademarks of Apple Inc.
