#!/bin/bash
# Makes git run scripts/private_data_guard.py before every commit and push. Git
# does not run hooks from a clone by itself, so scripts/test.sh calls this, and a
# developer never has to remember it.
#
# The hooks and a copy of the check go into the .git folder that all worktrees
# share. That way they also cover branches from before the check existed, which a
# core.hooksPath pointing into the checkout would not.
set -euo pipefail
cd "$(dirname "$0")/.."
# Nobody's Goatd data is on a GitHub Mac, and a downloaded copy has no git.
[[ -n "${CI:-}" ]] && exit 0
common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || exit 0
hooks="$common/hooks"
mkdir -p "$hooks"
# Moved into place, so a commit running in another worktree never reads half a file.
install_file() {
    cmp -s "$1" "$2" || { cp "$1" "$2.new.$$" && chmod +x "$2.new.$$" && mv "$2.new.$$" "$2"; }
}
hook=$(mktemp)
trap 'rm -f "$hook"' EXIT
cat > "$hook" <<'HOOK'
#!/bin/bash
# goatd-private-data-guard: written by scripts/install_hooks.sh. Your own hook
# goes next to this file as <hook name>.local and runs first.
name=$(basename "$0"); folder=$(cd "$(dirname "$0")" && pwd)
input=""; [[ "$name" == pre-push ]] && input=$(cat)
if [[ -x "$folder/$name.local" ]]; then
    "$folder/$name.local" "$@" <<< "$input" || exit $?
fi
[[ "$name" == pre-push && -z "$input" ]] && exit 0
exec /usr/bin/python3 -I "$folder/private_data_guard.py" "$name" "$@" <<< "$input"
HOOK
install_file scripts/private_data_guard.py "$hooks/private_data_guard.py"
for name in pre-commit commit-msg pre-push; do
    if [[ -e "$hooks/$name" ]] && ! grep -q goatd-private-data-guard "$hooks/$name"; then
        if [[ -e "$hooks/$name.local" ]]; then
            echo "Cannot install the $name check: $hooks/$name and $name.local both exist." >&2
            exit 1
        fi
        mv "$hooks/$name" "$hooks/$name.local"
    fi
    install_file "$hook" "$hooks/$name"
done
