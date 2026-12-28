# Goatd docs

- [Screenshot spec](screenshots.md): what the Shottr replacement does, what it leaves out, and why.
- [Updates](updates.md): how Goatd finds, checks and installs a new version.
- [Mouse and keyboard on two Macs](mouse-keyboard.md): set up, how it works, and its limits.

## Build

- `./scripts/make_signing_identity.sh`: run once per Mac. Creates the "Goatd Local" certificate, so
  macOS keeps the Screen Recording permission when Goatd is rebuilt.
- `./scripts/build_app.sh --install`: builds, signs and copies Goatd to `/Applications`.
- `./scripts/update.sh`: gets the newest code, then builds, installs and reopens Goatd. Edits and commits
  of your own are kept.
- `./scripts/test.sh`: core checks and an app build, in about 10 seconds.
- `./scripts/install_hooks.sh`: makes git refuse a commit or push that contains your own Goatd hotkeys, settings
  or captures. `test.sh` runs it for you.
- `./scripts/test_update.sh`: updates a running Goatd. Only on a GitHub Mac, where the Update check runs it.
- `./scripts/build_dmg.sh`: builds `dist/Goatd.dmg`, the installer, for Apple silicon and Intel.

## Release

1. Raise `CFBundleShortVersionString` in `Resources/Info.plist` and merge it.
2. On the newest `main`, run `./scripts/release.sh NOTES.md`. It builds the installer, signs it with the
   Developer ID certificate in the keychain, and publishes it. It refuses a version or build number that
   does not go up.

Every Goatd from 0.3.0 on then offers the new version within a few hours. See [Updates](updates.md).

Apple notarization removes the **Open Anyway** step for new users. The script notarizes when its login is
stored on the Mac. Store it once, with an
[app-specific password](https://support.apple.com/en-us/102654):

```bash
xcrun notarytool store-credentials goatd
```

After the first notarized release, take the **Open Anyway** steps out of the README.
