<p align="center"><img src=".github/icon.png" width="128" height="128" alt=""></p>
<h1 align="center">ReglowPad</h1>
<p align="center">Turn an old iPad into an extra display for your Mac, over USB or Wi-Fi.</p>

ReglowPad gives early iPads, such as the iPad 2 and the first iPad mini, a second life as a Mac display. A menu bar app on the Mac creates the display and streams it; a free app on the jailbroken iPad shows it.

Inspired by [GranPad](https://github.com/Kitround/GranPad) by Kitround, and built on its code. What ReglowPad adds:

- **Wi-Fi with no setup.** Plug the iPad in once. The Mac and the iPad then find each other by themselves, and the picture is encrypted.
- **It survives a loose cable.** The display stays for 15 seconds after a drop, so your windows don't jump home. If the iPad is on the same Wi-Fi, the picture carries on there, and goes back to USB when the cable does.
- **It adapts.** The iPad reports how late the picture is, and the Mac lowers the bit rate while the link is slow. The menu shows the delay.
- **Portrait mode** and **two-finger scrolling**.

## Requirements

- A Mac with macOS 14 or later.
- A jailbroken iPad on iOS 9: iPad 2, iPad 3, iPad 4 or iPad mini 1.
- A USB cable, at least the first time.

Tested on an iPad mini 1 with iOS 9.3.6 and a MacBook Pro (M1 Pro) with macOS 27. Reports from other models are welcome.

Without a jailbreak, the paid [Yam Display](https://apps.apple.com/us/app/yam-display/id1024395134) app works too, over USB only.

## Install

### Mac

1. Download `reglowpad-mac.zip` from the [latest release](https://github.com/EdwardPham1615/ReglowPad/releases/latest), unzip it and move **ReglowPad** to Applications.
2. Open it. macOS blocks it the first time because it isn't notarized: open **System Settings › Privacy & Security**, scroll down and click **Open Anyway**. ReglowPad then lives in the menu bar.
3. When the iPad first connects, turn ReglowPad on in **System Settings › Privacy & Security › Screen Recording**, then quit and reopen it.
4. When macOS asks to let ReglowPad find devices on your local network, allow it: Wi-Fi needs it.

### iPad

1. Jailbreak it, at your own risk. On iOS 9.3.5 and 9.3.6, see the [Carbon guide](https://ios.cfw.guide/using-carbon).
2. In Cydia, tap **Sources › Edit › Add**, enter `https://edwardpham1615.github.io/ReglowPad/`, then install **ReglowPad**.

If you use GranPad, quit it on both sides: the two can't run at the same time.

## Use

1. Open ReglowPad on the Mac and on the iPad, and connect them with a USB cable. The display appears in **System Settings › Displays**.
2. Unplug the cable whenever you like. With both on the same network, the picture moves to Wi-Fi within a few seconds. From then on you don't need the cable: just open ReglowPad on the iPad.

ReglowPad has to stay open on the iPad's screen. USB is smoother than Wi-Fi; a 5 GHz network helps.

The menu bar icon has the settings:

- **Display Size**: the iPad's own size, or a larger desktop drawn smaller.
- **Portrait**: an upright desktop. Start with the iPad in landscape, then turn it clockwise.
- **Smoothing**: draws at 2× then scales down, for sharper text.
- **Frame Rate** and **Bit Rate**: the most ReglowPad will use. Lower them on a busy Mac or network.
- **Touch**: tap, drag, and scroll with two fingers. macOS asks for Accessibility access. Off by default.
- **Block Mouse**: keeps the Mac's pointer off the iPad.
- **Wi-Fi**: turn it off to use the cable only.
- **Forget Paired iPads**: they have to be plugged in again before using Wi-Fi.
- **Open at Login**.

## Wi-Fi and security

The first time you plug the iPad in, the Mac gives it a random 256-bit key through the cable. Over Wi-Fi, each side has to prove it holds that key, and everything is encrypted with AES-128 and authenticated with HMAC-SHA256. The protocol is described at the top of [`shared/channel.c`](shared/channel.c). It has not been independently audited, and it has no forward secrecy: someone who records the traffic and later steals the key could read it.

The Mac keeps the keys in `~/Library/Application Support/ReglowPad`, readable by your user only.

## Build from source

You need the Xcode Command Line Tools, not Xcode.

- `make install` builds the Mac app and installs it.
- `make deb` builds the iPad package and the Cydia source. It downloads the iOS 9.3 SDK from [theos/sdks](https://github.com/theos/sdks).
- `make test` runs the tests. It adds a display to your Mac for a few seconds.

By default the Mac app is signed ad hoc, so macOS asks for Screen Recording again after every build. To avoid that, set `SIGN` to a code signing certificate of yours in `local.mk`.

## License

[MIT](LICENSE). ReglowPad contains code from GranPad, © Kitround, under the same license. It isn't affiliated with GranPad, Yam Display or Apple.
