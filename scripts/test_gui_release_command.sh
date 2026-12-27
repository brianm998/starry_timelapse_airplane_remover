#!/bin/bash
# Tests gui/release.sh and gui/local_release.sh: the version, build number and architectures reach
# xcodebuild on its command line, and the Xcode project is not edited, whether the archive works or not.
# The scripts run in a scratch copy with stub tools: nothing is built, signed or notarized.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

mkdir -p "$T/bin" "$T/gui/star.xcodeproj" "$T/StarCore/Sources/StarCore"
cp "$ROOT/gui/release.sh" "$ROOT/gui/local_release.sh" "$T/gui/"
cp "$ROOT/gui/star.xcodeproj/project.pbxproj" "$T/gui/star.xcodeproj/"
cp "$ROOT/StarCore/version.pl" "$T/StarCore/"
cp "$ROOT/StarCore/Sources/StarCore/Config.swift" "$T/StarCore/Sources/StarCore/"
printf 'preflight_%s() { :; }\n' eigen decision_trees_release gui_videos ffmpeg finish > "$T/preflight.sh"
cat > "$T/bin/xcodebuild" <<'STUB'
#!/bin/bash
printf '%s\n' "$@" >> "$XCODEBUILD_LOG"
exit "${XCODEBUILD_STATUS:-0}"
STUB
printf '#!/bin/bash\n' > "$T/bin/pkgbuild"
chmod +x "$T/bin/xcodebuild" "$T/bin/pkgbuild"

VERSION="$(cd "$ROOT/StarCore" && perl version.pl)"
fail=0
check() { # <name> <command...>
    local name="$1"; shift
    if "$@"; then echo "ok: $name"; else echo "FAIL: $name"; fail=1; fi
}
run() { # <script> <xcodebuild status> [VAR=value...]
    local script="$1" status="$2"; shift 2
    : > "$T/args"
    rc=0
    (cd "$T/gui" && env -u STAR_BUILD_NUMBER -u APPLE_API_KEY_PATH PATH="$T/bin:$PATH" \
        XCODEBUILD_LOG="$T/args" XCODEBUILD_STATUS="$status" \
        STAR_ADHOC_SIGNING=true STAR_SKIP_NOTARIZATION=true "$@" bash "$script" >/dev/null) || rc=$?
}
has() { grep -qxF -- "$1" "$T/args"; }
lacks() { ! grep -q -- "^$1=" "$T/args"; }
project_unchanged() { cmp -s "$ROOT/gui/star.xcodeproj/project.pbxproj" "$T/gui/star.xcodeproj/project.pbxproj"; }

for status in 0 65; do
    run release.sh "$status" STAR_BUILD_NUMBER=42
    check "release.sh exits $status" test "$rc" = "$status"
    check "release.sh passes the version" has "MARKETING_VERSION=$VERSION"
    check "release.sh passes the build number" has "CURRENT_PROJECT_VERSION=42"
    check "release.sh builds all architectures" has "ONLY_ACTIVE_ARCH=NO"
    check "release.sh leaves the project alone" project_unchanged

    run local_release.sh "$status"
    check "local_release.sh exits $status" test "$rc" = "$status"
    check "local_release.sh passes the version" has "MARKETING_VERSION=$VERSION"
    check "local_release.sh keeps the active architecture only" lacks ONLY_ACTIVE_ARCH
    check "local_release.sh leaves the project alone" project_unchanged
done

run release.sh 0
check "release.sh without a build number passes none" lacks CURRENT_PROJECT_VERSION

exit $fail
