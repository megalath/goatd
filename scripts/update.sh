#!/bin/bash
# Updates a Goatd that someone built from this code: gets the newest code, builds it,
# installs it and opens it again. The download has its own Update button instead.
#
# More than a git pull, because a pull fails for copies from before the repository
# was restarted on 2026-12-28, and leaves the build, quitting and reopening to you.
# Never throws away work: git refuses to overwrite edited files, and code that a
# restarted repository no longer has stays in a branch.
#
# Also run as "git show origin/main:scripts/update.sh | bash" by copies too old to
# have it. So there may be no file to find the folder by, and everything is in a
# function, because bash would otherwise read a script that the update just replaced.
set -euo pipefail

fail() { echo "$1" >&2; exit 1; }

# Asks like the Dock does, so Goatd saves open edits. Not "tell application to quit",
# because macOS then asks whether Terminal may control Goatd.
quit_goatd() {
    osascript -l JavaScript >/dev/null <<'JS'
ObjC.import("AppKit")
const running = $.NSRunningApplication.runningApplicationsWithBundleIdentifier("com.megalath.goatd")
for (let i = 0; i < running.count; i++) running.objectAtIndex(i).terminate
JS
    for _ in $(seq 1 50); do
        pgrep -x Goatd >/dev/null || return 0
        sleep 0.2
    done
    fail "Goatd did not quit. Quit it from its menu bar icon, then run this again."
}

get_newest_code() {
    # Merging or resetting another branch, or finishing a merge, is not ours to do.
    [ "$(git branch --show-current)" = main ] || fail "This copy is not on the main branch. Run 'git switch main', then run this again."
    ! git rev-parse --quiet --verify MERGE_HEAD >/dev/null || fail "A git merge is unfinished here. Finish it, then run this again."
    git fetch --quiet origin main
    local edited="Nothing was updated, because you changed files that the update changes too. Save your changes with 'git add -A && git commit -m \"My changes\"', then run this again."
    if git merge-base HEAD FETCH_HEAD >/dev/null; then
        if ! git merge --quiet --ff --no-edit FETCH_HEAD; then
            git rev-parse --quiet --verify MERGE_HEAD >/dev/null || fail "$edited"
            git merge --abort
            fail "Nothing was updated, because your own commits clash with the update. Run 'git merge origin/main' to combine them, then run this again."
        fi
    else
        # Nothing in common: this copy is from before the restart.
        local old
        old="before-update-$(git rev-parse --short HEAD)"
        git branch --force "$old" HEAD
        git checkout --quiet -B main FETCH_HEAD || fail "$edited"
        echo "Goatd's code was restarted, so this copy now has the new one. The old code, with any commits of yours, is in the branch $old."
    fi
}

main() {
    cd "$(dirname "${BASH_SOURCE[0]:-.}")"
    cd "$(git rev-parse --show-toplevel)"
    [ -f scripts/build_app.sh ] || fail "Run this in the goatd folder."
    echo "Getting the newest code..."
    get_newest_code
    echo "Building. This can take a few minutes. Goatd then closes and opens again, so finish any recording first."
    # Twice, so that Goatd keeps running until the new one is known to build. The
    # second time only packs what the first one compiled.
    ./scripts/build_app.sh
    quit_goatd
    ./scripts/build_app.sh --install
    open /Applications/Goatd.app
    echo "Goatd is up to date."
}

main "$@"; exit
