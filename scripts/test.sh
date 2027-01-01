#!/bin/bash
# Runs all checks. The Command Line Tools have no XCTest, so the checks are a
# normal executable that exits non-zero on failure.
set -euo pipefail
cd "$(dirname "$0")/.."
# The first line also makes sure this clone has the commit check for private data.
# Debug builds, because they take seconds where a release build takes minutes. The
# installer check makes the release build when something that can break it changes.
scripts/install_hooks.sh
scripts/test_private_data_guard.sh
swift build
swift run --skip-build GoatdCoreChecks
# No check here opens a window or drives the mouse. A suite that clicked every
# editor control took over the Mac for minutes and was removed on request; test a
# UI change by hand, one action, on the change itself.
exit 0
