# Audio Lock: an open source SoundSource alternative for Mac

A free, open source alternative to SoundSource for one job: keeping your Mac on the microphone and speaker you choose,
even when macOS tries to switch.

It also fixes muffled sound on AirPods and other Bluetooth headphones and speakers. When macOS uses their mic,
Bluetooth drops to a low-quality call mode. Audio Lock moves your Mac back to another mic.

**[See the website and try the demo](https://smithshelke.github.io/audio-lock/)**

<picture><source srcset="docs/desktop-dark.png" media="(prefers-color-scheme: dark)"><img src="docs/desktop.png" alt="Audio Lock’s menu, open in a Mac’s menu bar"></picture>

## Install the app

1. [Download Audio Lock](https://github.com/smithshelke/audio-lock/releases/latest/download/Audio-Lock.dmg) and open the file.
2. Drag Audio Lock into the Applications folder.
3. Open it. The first time, macOS says it can't check the app, because it isn't registered with Apple yet. Click Done,
   open System Settings, then Privacy & Security, scroll down and click Open Anyway.
4. Choose your microphone and speaker. You can close the window: Audio Lock stays in your menu bar, also after a restart.

Click the menu bar icon to change your mic or speaker, turn it off, open the window or quit. Quit stops the lock until you
open the app or log in again. To hide only the icon, hold Command and drag it off the menu bar. Opening the app brings it back.

To remove it, choose Turn Off and then Quit in the menu, and drag it from Applications to the Trash.

## Install for the Terminal

With [Homebrew](https://brew.sh), on macOS 12 or later:

```bash
brew install smithshelke/tap/audio-lock
```

## Use

```
audio-lock status                                 show devices, and what is locked
audio-lock on [--mic <name>] [--speaker <name>]   start now, and at every login
audio-lock off                                    stop, and no longer start at login
audio-lock use [--mic <name>] [--speaker <name>]  switch once, now
```

For example, to use the built-in mic and AirPods for sound:

```bash
audio-lock on --mic "MacBook" --speaker "AirPods"
```

Part of a name is enough, in upper or lower case. Each `on` replaces the settings from the last one, so give the mic
and the speaker together to lock both.

- **Locked mic or speaker:** used whenever it is connected. When it comes back, so does the lock.
- **Mic not locked, or not connected:** if macOS picks a Bluetooth mic, Audio Lock goes back to the last other mic you
  used, then the built-in one. Any other mic is left alone.
- **Speaker not locked, or not connected:** macOS decides.

It works with any device. Bluetooth ones are recognised by how they connect, not by name. It never listens to your mic
and never goes online.

## Compared with SoundSource

[SoundSource](https://rogueamoeba.com/soundsource/), by Rogue Amoeba, is a full audio control app with volume and output
for each app, an equalizer and effects. Audio Lock has none of those. It covers keeping your chosen mic and speaker, for
free.

## Good to know

- An app that already has a device open, or is set to use one by name, can keep it until you restart the call or change
  the device in that app.
- If two devices have the same name, Audio Lock can't tell them apart.
- After an upgrade, run `on` again, or log out and back in, to start the new version.
- It builds for Apple silicon and Intel. So far it has been run on macOS 27 with Apple silicon.
- Log: `~/Library/Logs/audio-lock.log`

## Remove the Terminal version

```bash
audio-lock off
brew uninstall audio-lock
```

## Build it yourself

You need Xcode or Apple's command line tools (`xcode-select --install`).

```bash
git clone https://github.com/smithshelke/audio-lock.git
cd audio-lock
swiftc -O audio-lock.swift -o audio-lock
```

Then use `./audio-lock` in place of `audio-lock`. If you move the folder, run `./audio-lock on` again.

`app/build.sh` builds the app and the DMG into `build`.

## Licence

[MIT](LICENSE). SoundSource is a product of Rogue Amoeba Software, Inc. Audio Lock is a separate project and isn't
connected with them.
