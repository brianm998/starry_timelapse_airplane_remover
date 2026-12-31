#!/usr/bin/env bash
# Profile star on Apple silicon: see plans/APPLE_SILICON_PROFILE.md.
# Builds the release cli with scripts/profile/instrumentation.patch (timers only) in a scratch
# worktree of this checkout, then runs profile_run.py with the arguments given here.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(git -C "$here" rev-parse --show-toplevel)"
build="$root/.build/profile-worktree"
if [ ! -d "$build" ]; then
    git -C "$root" worktree add --detach "$build" HEAD
    git -C "$build" apply "$here/instrumentation.patch"
fi
(cd "$build" && bash .mason/scripts/link-artifacts.sh)
/usr/bin/arch -arm64 /usr/bin/swift build -c release --package-path "$build/cli"
exec /usr/bin/arch -arm64 /usr/bin/python3 -B "$here/profile_run.py" --star "$build/cli/.build/release/star" "$@"
