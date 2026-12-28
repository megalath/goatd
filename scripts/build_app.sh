#!/bin/bash
# Builds dist/Goatd.app. Pass --install to also copy it to /Applications.
#
# macOS ties permissions such as Screen Recording to the code signature, so a build
# signed another way loses them while System Settings still shows them as on. This
# picks the Developer ID that release.sh signs with, so a local build and the
# download are the same app to macOS. Without one it uses the certificate from
# make_signing_identity.sh, and without that an ad hoc signature, new every build.
# GOATD_SIGN_IDENTITY names another one. GOATD_ARCHS lists the processors to build
# for. The default is this Mac's own, because the installer's two take twice as long.
set -euo pipefail
cd "$(dirname "$0")/.."

# One build per processor, side by side, joined with lipo. A single swift build for
# both needs the full Xcode, and this has to work with only the Command Line Tools.
# Each has its own build folder, because newer SwiftPM writes every processor's app
# to the same path and one build would replace the other.
build() {
    swift build -c release --product Goatd --scratch-path ".build/$1" \
        --triple "$1-apple-macosx15.0" -Xswiftc -Osize -Xlinker -dead_strip "${@:2}"
}
builds=()
for arch in ${GOATD_ARCHS:-$(uname -m)}; do
    build "$arch" &
    builds+=($!)
done
# One at a time: waiting for several reports only the last one's failure.
for pid in "${builds[@]}"; do wait "$pid"; done
binaries=()
for arch in ${GOATD_ARCHS:-$(uname -m)}; do
    binaries+=("$(build "$arch" --show-bin-path)/Goatd")
done
app=dist/Goatd.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
lipo -create "${binaries[@]}" -output "$app/Contents/MacOS/Goatd"
strip -x "$app/Contents/MacOS/Goatd"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
# The time of the commit, not the number of commits: a count drops between branches
# and starts over when the repository does, and macOS and the updater need it to rise.
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(TZ=UTC git log -1 --format=%cd --date=format-local:%Y%m%d.%H%M)" "$app/Contents/Info.plist"

identity="${GOATD_SIGN_IDENTITY:-}"
if [ -z "$identity" ]; then
    # By fingerprint, because the same certificate can be in the keychain twice and
    # codesign refuses a name that matches more than one.
    identity=$(security find-identity -v -p codesigning | awk '/Developer ID Application/ { print $2; exit }')
fi
if [ -z "$identity" ]; then
    identity=-
    security find-certificate -c "Goatd Local" >/dev/null 2>&1 && identity="Goatd Local"
fi
# Apple only notarizes a signature that carries its timestamp.
timestamp=--timestamp=none
developer_ids=$(security find-identity -v -p codesigning | grep "Developer ID Application" || true)
if [ "$identity" != "-" ] && [[ "$developer_ids" == *"$identity"* ]]; then timestamp=--timestamp; fi
codesign --force --options runtime "$timestamp" --entitlements Resources/Goatd.entitlements --sign "$identity" "$app"
codesign --verify --strict "$app"
[ "$identity" = "-" ] && echo "Signed ad hoc: Screen Recording is lost on each rebuild. Run scripts/make_signing_identity.sh once to keep it."
echo "Built $app"

if [ "${1:-}" = "--install" ]; then
    installed=/Applications/Goatd.app
    # When the new build does not meet the old one's signing requirement, macOS keeps
    # switches that are on and do nothing. Clear them, so Goatd asks again just once.
    if [ -d "$installed" ]; then
        requirement=$(codesign -d -r- "$installed" 2>/dev/null | sed -n 's/^designated => //p')
        if [ -z "$requirement" ] || ! codesign --verify -R="$requirement" "$app" 2>/dev/null; then
            tccutil reset All com.megalath.goatd
            echo "Signed differently from the installed Goatd: allow its permissions again, once."
        fi
    fi
    rm -rf "$installed"
    ditto "$app" "$installed"
    echo "Installed /Applications/Goatd.app"
fi
