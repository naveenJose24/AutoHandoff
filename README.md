<p align="center">
  <img src="docs/banner.svg" alt="AutoHandoff: Mac goes quiet, your headphones switch to your iPhone" width="100%">
</p>

<p align="center">
  <a href="https://github.com/naveenJose24/AutoHandoff/releases/latest"><img src="https://img.shields.io/github/v/release/naveenJose24/AutoHandoff?label=download&color=0b5d63" alt="Download"></a>
  <img src="https://img.shields.io/badge/macOS-14.2%2B-0b5d63" alt="macOS 14.2+">
  <img src="https://img.shields.io/badge/Apple%20Silicon%20%2B%20Intel-supported-0b5d63" alt="Apple Silicon and Intel">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-0b5d63" alt="MIT license"></a>
</p>

<p align="center"><b><a href="https://naveenjose24.github.io/AutoHandoff/">Website</a> · <a href="https://github.com/naveenJose24/AutoHandoff/releases/latest">Download</a> · <a href="#install">Install</a> · <a href="https://github.com/naveenJose24/AutoHandoff/issues">Report a problem</a></b></p>

# AutoHandoff

**Makes Sony WH-1000XM4 (and other multipoint headphones) switch from your Mac to your iPhone automatically.**

With multipoint, the headphones only switch to your iPhone after the Mac stops streaming audio. macOS often keeps that stream open after you pause. A paused browser tab, Spotify or Zoom is enough. So the iPhone never gets the headphones until you disconnect them by hand in the Mac's Bluetooth settings.

AutoHandoff is a tiny background agent for macOS that fixes this:

- **Mac goes silent for 1.5 s:** it moves the Mac's sound off the headphones (onto the muted built-in speakers). The Mac's audio stream stops, so the headphones switch to the iPhone.
- **Mac plays again:** sound goes straight back to the headphones. They stay connected over Bluetooth, so there's no 3–5 s reconnect.
- **Menu bar icon:** a headphone icon with a small SONY label. It's bright when the headphones are on the Mac and dimmed when they're free for the iPhone. Click it for: Listening Mode, Send to iPhone now, Bring back to Mac, Pause, Hide menu bar icon.
- **Listening Mode in the menu:** switch the headphones between **Noise Cancelling**, **Ambient Sound** and **Off** straight from the SONY menu, with a checkmark on the current mode — no need to open the Sony app or hunt for the earcup button. (XM4 only for now; needs the Sony app on your phone closed, since the headphones take one control app at a time.)
- **Keeps your volume:** it restores the Mac's headphone volume after the switch back, so the iPhone's level doesn't carry over.
- **Fallback:** if an app still holds the headphones, it disconnects them over Bluetooth and reconnects when the Mac plays again.
- **Never during calls:** it does nothing while any microphone is in use.
- **Leaves other headphones alone:** it does nothing unless your target headphones are connected and selected as the Mac's sound output, so AirPods automatic switching is untouched.

Measured on a Mac mini with WH-1000XM4: the Mac lets go about 2 s after you pause (default settings). After that, the headphones take another 1–2 s to start playing the iPhone's audio; that part happens in Sony's firmware.

## Install

Needs macOS 14.2 or newer (Apple Silicon or Intel). No Xcode needed.

1. Download `AutoHandoff-installer.zip` from [Releases](../../releases/latest) and unzip it.
2. In Terminal:
   ```bash
   cd ~/Downloads/AutoHandoff
   ./install.command
   ```
3. Allow the two macOS pop-ups: **Bluetooth** and **System Audio Recording**.
   No pop-up? System Settings → Privacy & Security → add `~/Applications/AutoHandoff` under **Bluetooth** and under **Screen & System Audio Recording** (system audio section).

That's it. It starts at every login.

### Different headphones or timing
```bash
./install.command "WH-1000XM5" 2.5 "XM5"   # name as shown in Bluetooth settings, seconds of silence, menu bar label
```
Works with any multipoint headphones whose name you pass (WH-1000XM5, Bose QC, Jabra, …). Only tested with WH-1000XM4.

### Menu bar icon
Hide it from its own menu (**Hide menu bar icon**) or with `./install.command icon off`. AutoHandoff keeps working either way. Show it again:
```bash
./install.command icon on
```
Change the label under the icon (default `SONY`) with a third option: `./install.command "WH-1000XM5" 1.5 "XM5"`.

### Uninstall
```bash
./install.command uninstall
```

### Log
```bash
tail -f ~/Library/Logs/AutoHandoff.log
```

## Good to know

- **The headphones connect to only 2 devices at a time.** Run it on the Mac you pair with your phone.
- **If the iPhone is still playing,** the headphones won't switch back to the Mac until you pause the iPhone. That's how the headphones' multipoint works.
- **System Audio Recording** is used only to check whether the Mac is making sound (a 0.2 s peak level). Nothing is recorded, saved or sent anywhere. AutoHandoff makes no network connections.
- **Listening Mode talks to the headphones directly.** It uses Sony's own Bluetooth control channel to read and set Noise Cancelling / Ambient / Off. The channel is opened only for a moment around a menu action and closed a few seconds later, so it never keeps the headphones tied to the Mac. The headphones allow one control app at a time, so close the Sony app on your phone while using it.
- **The binary is ad-hoc signed, not notarized.** `install.command` clears the download quarantine flag on the copy it installs. If you'd rather build it yourself, read `main.swift`, `menubar.swift` and `control.swift` (about 800 lines) and run `./build.sh install` (needs Xcode Command Line Tools).

## How it works

- `kAudioDevicePropertyDeviceIsRunningSomewhere` checks whether the headphones' output is open at all.
- If it is open, a short CoreAudio process tap (`CATapDescription`) checks for real sound. It only runs while an output is already running, so the Mac never looks busier than it is.
- After the silence timeout, it switches the default output device to the built-in speakers (muted).
- When those speakers start making sound, the default output switches back to the headphones.
- If an app still holds the headphones, `IOBluetoothDevice.closeConnection()` / `openConnection()` handle the fallback.
- Listening Mode uses an `IOBluetoothRFCOMMChannel` to Sony's control service, on its own thread, opened per action and closed after a short idle.
- It runs as a user LaunchAgent: `~/Library/LaunchAgents/local.autohandoff.plist`.

## License

MIT. Not affiliated with Sony or Apple. The illustration is original artwork, not a product photo.
