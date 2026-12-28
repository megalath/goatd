# Goatd agent rules

## Testing

- Test only what you changed, with one action on the real app. Never run a suite that clicks through the whole app or every editor control. It takes over the developer's Mac and makes it unusable while it runs.
- A full click-through is allowed once, only when the developer asks for it to confirm everything works. Never add one to the repo or to GitHub Actions.
- `scripts/test.sh` runs only the core checks and the app build. Neither opens a window, so it is safe to run. It takes about 10 seconds.
- Merge once `scripts/test.sh` passes on the final commit, merged with the newest `main`. Do not wait for the GitHub checks. If one fails after the merge, fix it right away.
- Exception: wait for the Installer check when a change touches packaging, and before publishing a release that includes such a change.

## One Goatd on this Mac

- The only Goatd that may run on the developer's Mac is `/Applications/Goatd.app`. Never open a build from `dist` or another folder, and never make a test copy with its own bundle id. A second bundle id gets past the single-instance check, so it adds a second Dock icon and its own rows in Privacy & Security.
- Test what needs a separate copy, such as updating, on a GitHub Mac, as `.github/workflows/installer.yml` does.
- Install with `scripts/build_app.sh --install`. It signs with the release certificate, so permissions survive. Do not sign or copy a build in by hand.
