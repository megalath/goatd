#!/bin/bash
# Runs all checks. The Command Line Tools have no XCTest, so the checks are a
# normal executable that exits non-zero on failure.
set -euo pipefail
cd "$(dirname "$0")/.."
# Debug builds, because they take seconds where a release build takes minutes. The
# installer check makes the release build when something that can break it changes.
swift build
swift run --skip-build GoatdCoreChecks
# No check here opens a window or drives the mouse. A suite that clicked every
# editor control took over the Mac for minutes and was removed on request; test a
# UI change by hand, one action, on the change itself.
exit 0
