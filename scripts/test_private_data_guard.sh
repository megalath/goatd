#!/bin/bash
# Proves that scripts/private_data_guard.py stops made-up private data and lets
# normal work through. It uses its own repo, remote and Goatd data in a temporary
# folder, so it never touches real settings or this repo's hooks.
set -euo pipefail
cd "$(dirname "$0")/.."
source=$PWD
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export GOATD_DATA_DIR="$tmp/data" GIT_CONFIG_GLOBAL=/dev/null
unset CI
id=0A1B2C3D-0000-4000-8000-00000000000A
mkdir -p "$tmp/data/History/$id" "$tmp/repo/scripts" "$tmp/shots"
cat > "$tmp/data/preferences.json" <<JSON
{"knownHotkeys": [], "screenshotsFolderPath": "$tmp/shots", "customHotkeys": [
  {"kind": "pasteText", "value": "Purple Walrus \"42\""},
  {"kind": "pasteText", "value": "zq7"},
  {"kind": "openWebsite", "value": "https://example.com/start"}]}
JSON
echo "made-up pixels" > "$tmp/shots/a.png"
echo "made-up history" > "$tmp/data/History/$id/thumbnail.png"

git init -q --bare "$tmp/remote.git"
cd "$tmp/repo"
git init -q -b main
git config user.name test; git config user.email test@example.com
git remote add origin "$tmp/remote.git"
cp "$source/scripts/private_data_guard.py" "$source/scripts/install_hooks.sh" scripts/
cp "$source/.gitignore" .
echo "see https://example.com/start" > README.md
mkdir -p docs/images; echo "made-up picture" > docs/images/ok.png
git add -A; git commit -qm start; git push -q origin main
printf '#!/bin/bash\ntouch "%s/own-hook-ran"\n' "$tmp" > .git/hooks/pre-push
chmod +x .git/hooks/pre-push
scripts/install_hooks.sh; scripts/install_hooks.sh

fail() { echo "Private data check: $1" >&2; exit 1; }
# Runs a command that must be refused, without repeating the private text.
refused() {
    local what=$1 out; shift
    if out=$("$@" 2>&1); then fail "$what was let through"; fi
    grep -q "^Refused: this would publish" <<< "$out" || fail "$what failed for another reason: $out"
    if grep -qiE "walrus|zq7" <<< "$out"; then fail "$what: the refusal shows the private text"; fi
}
# Stages one file, expects a refusal, and takes it back out.
refused_file() {
    mkdir -p "$(dirname "$2")"; cat > "$2"; git add -f "$2"
    refused "$1" git commit -qm x
    git rm -qf --cached "$2"; rm "$2"
}
refused_file "saved text" a.swift <<< 'let x = "purple walrus \"42\""'
refused_file "short saved text" a.swift <<< 'let x = "zq7"'
refused_file "encoded saved text" a.txt <<< "$(printf 'Purple Walrus "42"' | base64)"
refused_file "saved text in a file name" "zq7.txt" <<< x
refused_file "a renamed capture" docs/images/new.png < "$tmp/shots/a.png"
refused_file "a renamed history file" docs/images/new.png < "$tmp/data/History/$id/thumbnail.png"
refused_file "a new screenshot" "Goatd Screenshot 2030-01-01 at 10.00.00.png" <<< y
refused_file "a picture outside docs" Sources/x.png <<< y
refused_file "exported settings" backup.txt <<< '{"customHotkeys" : []}'
echo ok > ok.txt; git add ok.txt
refused "saved text in a message" git commit -qm 'Add purple walrus "42"'

# Normal work, a part of a word, and a link that was already there.
echo "xzq7x" >> ok.txt; echo "more" >> README.md; echo "new picture" > docs/images/ok.png
git add -A; git commit -qm "Normal work" || fail "normal work was refused"
git push -q origin main || fail "a normal push was refused"
[[ -e "$tmp/own-hook-ran" ]] || fail "the hook that was there before no longer runs"

# A commit that skipped the check is stopped at the push, also when a later one removes it.
echo 'Purple Walrus "42"' > b.txt; git add b.txt; git commit -qnm skip
git rm -q b.txt; git commit -qm "Take it out"
refused "a push" git push -q origin main

# git add leaves the app's files out by itself.
mkdir -p "$id"; touch "$id/document.json" "Goatd Recording 1.mp4" preferences.json
[[ -z "$(git status --porcelain)" ]] || fail "an ignore rule is missing"

# Unreadable settings must stop the commit, not turn the check off.
echo "{" > "$tmp/data/preferences.json"
echo z >> ok.txt
if git commit -qam x 2>/dev/null; then fail "unreadable settings turned the check off"; fi
echo "Private data check: passed"
