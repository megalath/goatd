#!/bin/bash
# Updates a real, running Goatd from one version to the next, then offers it one
# that is signed by someone else. Only for a throwaway Mac at GitHub, see
# .github/workflows/update.yml: it installs and starts Goatd.
#
# It exists because a broken updater cannot be repaired by an update. The copy it
# builds differs in three ways: it asks this script instead of GitHub, trusts a
# certificate made here instead of the Developer ID, and clicks the button itself.
# They are edits and not settings, because a setting that picks who may sign an
# update would be a way around the signature.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "Only on a GitHub Mac" >&2; exit 1; }

work=$(mktemp -d)
feed=http://localhost:8765
installed=/Applications/Goatd.app

# A keychain of its own, because codesign would ask to use a key in the login one.
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 2 -subj "/CN=Goatd Update Test" \
    -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning" \
    -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" -out "$work/id.p12" -passout pass:test
keychain="$work/test.keychain-db"
security create-keychain -p test "$keychain"
security import "$work/id.p12" -k "$keychain" -P test -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k test "$keychain" >/dev/null
security list-keychains -d user -s "$keychain" "$HOME/Library/Keychains/login.keychain-db"
leaf=$(/usr/bin/openssl x509 -in "$work/cert.pem" -outform der | shasum | cut -d' ' -f1)

FEED="$feed" LEAF="$leaf" python3 - <<'PY'
import os, re
def edit(path, old, new):
    text = open(path).read()
    assert text.count(old) == 1, (path, old)
    open(path, "w").write(text.replace(old, new))
feed = os.environ["FEED"]
core, updater = "Sources/GoatdCore/AppRelease.swift", "Sources/Goatd/Services/Updater.swift"
edit(core, "https://api.github.com/repos/megalath/goatd/releases/latest", feed + "/latest.json")
edit(core, "https://github.com/megalath/goatd/releases/download/", feed + "/")
text = open(updater).read()
text, count = re.subn(r'developer = """.*?"""', f'developer = "certificate leaf = H\\\\"{os.environ["LEAF"]}\\\\""', text, flags=re.S)
assert count == 1
open(updater, "w").write(text)
edit(updater, "            lastCheck = Date()\n", "            lastCheck = Date()\n            install()\n")
edit("Resources/Info.plist", "<key>NSHighResolutionCapable</key>",
     "<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict><key>NSHighResolutionCapable</key>")
PY
GOATD_SIGN_IDENTITY="$leaf" scripts/build_app.sh

# make VERSION SIGNER FOLDER
make() {
    mkdir -p "$work/$3" "$work/feed/$3"
    ditto dist/Goatd.app "$work/$3/Goatd.app"
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $1" "$work/$3/Goatd.app/Contents/Info.plist"
    codesign --force --options runtime --timestamp=none --entitlements Resources/Goatd.entitlements --sign "$2" "$work/$3/Goatd.app"
    hdiutil create -quiet -volname Goatd -srcfolder "$work/$3" -fs HFS+ -format UDZO "$work/feed/$3/Goatd.dmg"
    codesign --force --timestamp=none --sign "$leaf" "$work/feed/$3/Goatd.dmg"
}
offer() {
    echo "{\"tag_name\":\"v$1\",\"assets\":[{\"name\":\"Goatd.dmg\",\"browser_download_url\":\"$feed/$2/Goatd.dmg\"}]}" > "$work/feed/latest.json"
}
version() { /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$installed/Contents/Info.plist"; }
running() { pgrep -x Goatd || true; }
fail() { echo "FAILED: $1" >&2; exit 1; }
make 9.0.0 "$leaf" old
make 9.1.0 "$leaf" new
# In a genuine disk image, so the app inside has to be refused on its own.
make 9.2.0 - forged
python3 -m http.server 8765 --bind 127.0.0.1 --directory "$work/feed" > "$work/http.log" 2>&1 &
trap 'cat "$work/http.log"; kill %1' EXIT
# Goatd asks once when it starts, and then not for an hour.
curl --silent --fail --retry 20 --retry-delay 1 --retry-connrefused -o /dev/null "$feed/"

ditto "$work/old/Goatd.app" "$installed"
offer 9.1.0 new
open "$installed"
# At once, because a fast update replaces this process within seconds.
until before=$(running) && [ -n "$before" ]; do sleep 0.05; done
most=1
for _ in $(seq 1 90); do
    now=$(running)
    count=$(printf '%s' "$now" | grep -c . || true)
    [ "$count" -le "$most" ] || most=$count
    if [ "$(version)" = 9.1.0 ] && [ "$count" = 1 ] && [ "$now" != "$before" ]; then break; fi
    sleep 0.5
done
echo "version $(version), process $before then $(running), at most $most at once"
# Each on its own line with fail, because set -e ignores a failure inside a chain of &&.
[ "$(version)" = 9.1.0 ] || fail "the new version was not installed"
[ -n "$(running)" ] || fail "Goatd did not open again"
[ "$(running)" != "$before" ] || fail "the old Goatd is still the one running"
[ "$most" = 1 ] || fail "two were open at once"
codesign --verify --strict "$installed"

pkill -x Goatd
sleep 2
offer 9.2.0 forged
open "$installed"
for _ in $(seq 1 60); do grep -q "GET /forged/Goatd.dmg" "$work/http.log" && break; sleep 0.5; done
grep -q "GET /forged/Goatd.dmg" "$work/http.log" || fail "the forged version was never downloaded"
for _ in $(seq 1 60); do ls "${TMPDIR:-/tmp}"TemporaryItems/NSIRD_Goatd_* >/dev/null 2>&1 || break; sleep 0.5; done
sleep 3
screencapture -x "${RUNNER_TEMP}/refused.png" || true
echo "after the forged one: version $(version), process $(running)"
[ "$(version)" = 9.1.0 ] || fail "the forged version was installed"
[ -n "$(running)" ] || fail "Goatd closed"
if mount | grep -i NSIRD_Goatd; then fail "a disk image is still mounted"; fi
if ls -d "${TMPDIR:-/tmp}"TemporaryItems/NSIRD_Goatd_* 2>/dev/null; then fail "files were left behind"; fi
echo "Update test passed"
