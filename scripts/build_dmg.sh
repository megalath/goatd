#!/bin/bash
# Builds dist/Goatd.dmg, the installer people download from GitHub releases.
# release.sh publishes it, and the pull request checks install it on a clean Mac.
#
# A disk image, not a .pkg: Goatd is a single app with nothing to set up, and a
# .pkg needs a second Apple certificate. The file name has no version in it, so
# the README can link to the newest release for good.
set -euo pipefail
cd "$(dirname "$0")/.."

# Every Mac that can run macOS 15, so nobody has to know which processor they have.
GOATD_ARCHS="${GOATD_ARCHS:-arm64 x86_64}" scripts/build_app.sh

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
ditto dist/Goatd.app "$stage/Goatd.app"
ln -s /Applications "$stage/Applications"
# Finder's window layout: Goatd on the left, Applications on the right. It is a
# saved file because the usual way, scripting Finder, takes over the screen.
cp Resources/installer.DS_Store "$stage/.DS_Store"
rm -f dist/Goatd.dmg
hdiutil create -quiet -volname Goatd -srcfolder "$stage" -fs HFS+ -format UDZO dist/Goatd.dmg

identity="${GOATD_SIGN_IDENTITY:--}"
if [ "$identity" != "-" ]; then
    codesign --force --timestamp --sign "$identity" dist/Goatd.dmg
fi
hdiutil verify -quiet dist/Goatd.dmg
echo "Built dist/Goatd.dmg"
