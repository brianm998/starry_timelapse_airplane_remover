#!/usr/bin/env bash
# s4168 exit check for task #4065: the gui release scripts do not edit the tracked Xcode project.
set -euo pipefail
cd "$(dirname "$0")/../.."
if grep -n 'perl -pi' gui/release.sh gui/local_release.sh; then echo "FAIL: perl -pi" >&2; exit 1; fi
bash scripts/test_gui_release_command.sh
echo "s4168 ok"
