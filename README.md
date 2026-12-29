# Goatd

Goatd is a Mac menu bar app for screenshots, screen recording, keeping your Mac awake, and using one mouse and keyboard on two Macs. It does the jobs of [Shottr](https://shottr.cc/), [Loom](https://www.loom.com/), [Amphetamine](https://apps.apple.com/us/app/amphetamine/id937984704) and [Universal Control](https://support.apple.com/en-us/102459) in one app.

There is no account, no cloud and no tracking. Goatd uses the network for two things: asking GitHub whether there is a newer version, which you can turn off in Settings, and reaching your second Mac, if you turn that on.

![A screenshot open in the Goatd editor, with a box, numbered steps, an arrow, text and a blurred column](docs/images/editor.png)

## Features

### Screenshots

- Capture an area, a window, the full screen or a whole scrolling page.
- Copy text or a QR code straight from the screen.
- Mark up with arrows, lines, boxes, ovals, a pen, a highlighter, text and numbered steps.
- Hide private details with blur, a solid block or erase.
- Draw attention with a spotlight or magnifier, measure with a ruler, and pick colors.
- Crop, resize and rotate.
- Reopen any past capture and keep editing its marks. Nothing expires.

### Screen recording

- Record your screen, your camera, or both with your camera in a round bubble.
- Record a whole display or just an area.
- Include your microphone, the Mac's sound, or both.
- Choose 720p, 1080p or native quality, at 24, 30 or 60 frames per second.
- Recordings are saved as MP4 files.

![The Goatd recorder, set to record the screen with a camera bubble](docs/images/recorder.png)

### Keep awake

- Keep the Mac and its screen on until you turn it off.
- Optionally stay awake with the lid closed.

### One mouse and keyboard for two Macs

- Push the pointer off the edge of the screen to control a second Mac that also runs Goatd.
- Text, links, pictures and PDFs you copied go along. Copied files do not.
- Click **Discover** to find your other Mac on the local network, click **Approve** on both sides, and connect automatically over an encrypted link.

This is new and has not been tried on two real Macs yet, so please [report](https://github.com/megalath/goatd/issues/new) what you find. It is off until you turn it on. See [how to set it up](docs/mouse-keyboard.md).

## Install

You need macOS 15 or later. Goatd has been tested on macOS 27 with Apple silicon. The download also contains an Intel version, which nobody has tried yet.

### 1. Download and install

1. **[Download Goatd](https://github.com/megalath/goatd/releases/latest/download/Goatd.dmg)** and open the file.
2. Drag **Goatd** onto the **Applications** folder next to it.
3. Eject the Goatd disk in Finder. You can delete the download.

### 2. Open it for the first time

Apple has not checked Goatd yet, so macOS blocks it once:

1. Open **Goatd** from your Applications folder. macOS says it was not opened. Click **Done**.
2. Open **System Settings > Privacy & Security**, scroll down to the message about Goatd, and click **Open Anyway**.
3. Click **Open Anyway** again and enter your Mac password.

If you would rather not, you can [build Goatd yourself](#build-it-yourself).

### 3. Allow Screen Recording

1. Goatd opens a window that asks for Screen Recording. Click **Open System Settings**.
2. Turn on **Goatd** under **Privacy & Security > Screen & System Audio Recording**.
3. Go back to Goatd and click **Relaunch Goatd**.

Goatd now runs from the goat icon in your menu bar. Press <kbd>⇧</kbd><kbd>⌘</kbd><kbd>2</kbd> to take your first screenshot.

To start Goatd with your Mac, turn on **Open at login** in Goatd's Settings.

### Permissions

| Permission | Needed for |
| --- | --- |
| Screen Recording | Screenshots and screen recordings |
| Camera | Recording yourself |
| Microphone | Recording your voice |
| Accessibility | Sharing the mouse and keyboard, and pasting your saved text. Also lets Goatd scroll the page for you in a scrolling capture |
| Local Network | Finding your second Mac |

Staying awake when you plug in the charger with the lid closed needs your Mac password once. Goatd's Settings shows an **Allow** button for it when it applies.

## Shortcuts

| Action | Shortcut |
| --- | --- |
| Capture an area, or click a window | <kbd>⇧</kbd><kbd>⌘</kbd><kbd>2</kbd> |
| Copy text from the screen | <kbd>⇧</kbd><kbd>⌘</kbd><kbd>1</kbd> |
| Capture a scrolling page | <kbd>⇧</kbd><kbd>⌘</kbd><kbd>6</kbd> |
| Capture the full screen | <kbd>⇧</kbd><kbd>⌘</kbd><kbd>7</kbd> |
| Capture a window | <kbd>⇧</kbd><kbd>⌘</kbd><kbd>8</kbd> |
| Repeat the last area | <kbd>⌥</kbd><kbd>⇧</kbd><kbd>⌘</kbd><kbd>2</kbd> |
| Reopen the last screenshot | <kbd>⌥</kbd><kbd>⇧</kbd><kbd>⌘</kbd><kbd>Z</kbd> |
| Start or stop recording | <kbd>⇧</kbd><kbd>⌘</kbd><kbd>9</kbd> |
| Turn keep awake on or off | <kbd>⌥</kbd><kbd>⌘</kbd><kbd>A</kbd> |
| Move the mouse and keyboard to the other Mac | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>⌘</kbd><kbd>M</kbd> |

You can change all of them on Goatd's **Hotkeys** page.

### Your own hotkeys

On the **Hotkeys** page, click **Add hotkey** to paste text you use often, such as your email address, or to open an app, a file or a website. Then click **Set keys** and press the keys you want. A single top-row key works, with or without <kbd>fn</kbd>. It then stops doing its usual job, such as Dictation or volume. Other keys need <kbd>⌘</kbd>, <kbd>⌥</kbd> or <kbd>⌃</kbd>.

Pasting, and top-row keys without <kbd>fn</kbd>, need the Accessibility permission. The text is saved unencrypted on your Mac, so do not use it for passwords.

## Update

If you built Goatd yourself, see [Update your build](#update-your-build).

When a new version is out, the goat in your menu bar gets a dot. Click **Update to Goatd** in its menu, or the **Update** button in the Goatd window. Goatd downloads the new version, checks that it is genuine, installs it and opens again. Your settings and captures stay.

Goatd 0.2.0 does not have this button yet. To move on from it:

1. Quit Goatd from its menu bar icon.
2. [Download the newest Goatd](https://github.com/megalath/goatd/releases/latest/download/Goatd.dmg), open it, and drag Goatd onto **Applications** again. Choose **Replace**.
3. Open Goatd. If macOS blocks it, click **Open Anyway** as you did the first time.

[Releases](https://github.com/megalath/goatd/releases) lists what changed.

If you switch from a copy you built yourself to the download, macOS asks for Goatd's permissions one more time.

## Uninstall

1. Turn off **Open at login** in Goatd's Settings, then quit Goatd.
2. Move Goatd from your Applications folder to the Trash.
3. To also delete your capture history and settings, move `~/Library/Application Support/Goatd` to the Trash.
4. If you allowed staying awake with the lid closed, remove that permission:

   ```bash
   sudo rm /etc/sudoers.d/goatd-keep-awake
   ```

Saved files stay in `~/Pictures/Screenshots` and `~/Movies/Goatd`.

## Troubleshooting

**Screen Recording is on, but Goatd still asks for it.** Select Goatd in the Screen Recording list, remove it with **−**, add it again, and relaunch Goatd. The switch can belong to an older build.

**A shortcut does nothing.** Another app may be using it. Goatd's Hotkeys page marks shortcuts that are taken. Quit the other app or choose a different shortcut.

**macOS says it cannot open Goatd.** Follow [Open it for the first time](#2-open-it-for-the-first-time). If there is no **Open Anyway** button, open Goatd once more and look again. On a Mac that your work or school manages, the button may be turned off.

## Help and feedback

Found a bug, need help or have an idea? [Open an issue](https://github.com/megalath/goatd/issues/new). For a bug, include your macOS version and what you did just before it happened. Issues are public, so check screenshots for private details first.

## Build it yourself

This takes a few Terminal commands and no Apple developer account. You need Apple's Command Line Tools 27 or Xcode 27, because older versions lack the macOS 27 SDK.

1. Install the Command Line Tools, unless you have Xcode 27:

   ```bash
   xcode-select --install
   ```

   This should then print 27 or higher. If not, update in **System Settings > General > Software Update**.

   ```bash
   xcrun --sdk macosx --show-sdk-version
   ```

2. Get the code:

   ```bash
   git clone https://github.com/megalath/goatd.git && cd goatd
   ```

3. Create a signing certificate, once per Mac. It lets macOS remember Goatd's permissions when you rebuild, and it never leaves your Mac.

   ```bash
   ./scripts/make_signing_identity.sh
   ```

4. Quit Goatd if it is running, then build and install:

   ```bash
   ./scripts/build_app.sh --install
   ```

   Ignore the warnings. If macOS asks whether `codesign` may use the key, enter your Mac password and choose **Always Allow**. It is done when you see `Installed /Applications/Goatd.app`.

### Update your build

Finish any recording, then run this in the `goatd` folder:

```bash
./scripts/update.sh
```

It gets the newest code, builds it, installs it and opens Goatd again. If you changed the code, your changes are never thrown away.

If it says `no such file or directory`, your copy is older than the script. Run this once instead:

```bash
git fetch origin && git show origin/main:scripts/update.sh | bash
```

The **Update** button works too. It replaces your build with the download.

## Development

Goatd is written in Swift with no third-party dependencies. `./scripts/test.sh` runs the core checks and builds the app. More is in the [docs](docs/README.md).

## License

Goatd is open source under the [MIT License](LICENSE). You can use, change, share and sell it, as long as you keep the copyright and license notice.
