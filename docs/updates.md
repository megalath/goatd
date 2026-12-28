# Updates

Goatd shows a dot on its menu bar icon and an **Update** button when a newer version is on
[GitHub](https://github.com/megalath/goatd/releases). One click downloads it, installs it and opens
Goatd again. The first version with the button is 0.3.0.

## How it works

1. Goatd asks GitHub for the latest release when it starts and about every 6 hours. **Look for updates**
   in Settings turns this off. It sends nothing about you, but GitHub sees your IP address, as with any
   website.
2. It offers the release when its version number is higher. The build number does not count.
3. After the click it downloads `Goatd.dmg` and refuses it unless Goatd's developer signed it with their
   Apple Developer ID. It checks the disk image before opening it, and the app after copying it.
4. It also refuses an app that is not newer, or that needs a newer macOS.
5. It swaps the old app for the new one in one step, then restarts.

A failure at any step leaves the installed Goatd as it was and says why.

## What a restart keeps

- Keep awake stays on, also with the lid closed. The Mac does not get a chance to sleep in between.
- Mouse and keyboard sharing gives the mouse back to its own Mac, then connects again.
- Open editors and the main window come back.
- A recording or capture is never cut off. The restart waits until it is done.

## Limits

- Goatd must be able to replace itself. If your account cannot change the Applications folder, an
  administrator has to install the new version.
- macOS ties permissions to the signature. A copy you built yourself is signed differently, so macOS asks
  for its permissions again after its first update.
- A build of unreleased code already has the next version number, so it is not offered that release.
