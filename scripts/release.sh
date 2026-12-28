#!/bin/bash
# Publishes the installer as a GitHub release. Usage: scripts/release.sh NOTES.md
#
# To release, raise CFBundleShortVersionString in Resources/Info.plist, merge it,
# and run this on main. It runs on a Mac, not in GitHub Actions, because the
# Developer ID key is in that Mac's keychain and never has to leave it.
#
# Apple notarization runs when its login is stored. Store it once with:
#   xcrun notarytool store-credentials goatd
set -euo pipefail
cd "$(dirname "$0")/.."

notes="${1:?Pass a file with the release notes}"
[ -s "$notes" ] || { echo "$notes is missing or empty" >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "Commit or remove local changes first" >&2; exit 1; }
git fetch --quiet --tags origin main
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || { echo "Releases are made from the newest main" >&2; exit 1; }

# Both numbers must go up. The build number is the time of the commit, so building
# on the last release is enough for that one.
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
last=$(git tag --list 'v*' --sort=-version:refname | head -1)
if [ -n "$last" ]; then
    highest=$(printf '%s\n' "${last#v}" "$version" | sort -V | tail -1)
    [ "$version" != "${last#v}" ] && [ "$highest" = "$version" ] || { echo "Version $version is not higher than $last. Raise it in Resources/Info.plist" >&2; exit 1; }
    git merge-base --is-ancestor "$last" HEAD || { echo "This commit does not build on $last" >&2; exit 1; }
fi

# By fingerprint, because the same certificate can be in the keychain twice and
# codesign refuses a name that matches more than one.
identity="${GOATD_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Developer ID Application/ { print $2; exit }')}"
[ -n "$identity" ] || { echo "No Developer ID certificate. An ad hoc release would lose everyone's permissions on each update" >&2; exit 1; }
GOATD_SIGN_IDENTITY="$identity" scripts/build_dmg.sh

# Every installed Goatd refuses an update that fails this, so do not publish one.
# The same team is in Sources/Goatd/Services/Updater.swift.
for made in dist/Goatd.dmg dist/Goatd.app; do
    codesign --verify --strict -R='anchor apple generic and certificate leaf[subject.OU] = "XM867SP876"' "$made"
done

if xcrun notarytool history --keychain-profile goatd >/dev/null 2>&1; then
    xcrun notarytool submit dist/Goatd.dmg --keychain-profile goatd --wait
    # Fails when Apple rejected it, so a rejected installer is never published.
    xcrun stapler staple dist/Goatd.dmg
else
    echo "NOT NOTARIZED: no working \"goatd\" notary login, so people must click Open Anyway." >&2
fi

gh release create "v$version" dist/Goatd.dmg --target "$(git rev-parse HEAD)" --title "Goatd $version" --notes-file "$notes"
