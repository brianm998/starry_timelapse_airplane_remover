#!/usr/bin/env bash
# s2481 exit check for task #2500: opencv/ci_release_asset.sh retries a failed download, shows gh's error, gives a
# distinct exit code (3) only for a really missing asset, and never uses a corrupt tarball. A fake `gh` on PATH;
# the real script is copied beside a stub cache_key.sh so nothing is extracted into opencv/.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/src" "$tmp/payload/lib/macos" "$tmp/payload/include"
cp "$root/opencv/ci_release_asset.sh" "$tmp/src/"
printf '#!/bin/bash\necho KEY\n' > "$tmp/src/cache_key.sh"; chmod +x "$tmp/src/cache_key.sh"
asset="pre-KEY.tar.gz"
touch "$tmp/payload/lib/macos/libopencv2.a"
tar -czf "$tmp/good.tar.gz" -C "$tmp/payload" lib include
echo "not a tarball" > "$tmp/bad.tar.gz"

cat > "$tmp/bin/gh" <<'GH'
#!/bin/bash
# FAKE_FAILS: downloads that fail first; FAKE_TARBALL: file served; FAKE_LISTING: asset names; FAKE_LIST_FAIL=1
echo "$*" >> "$FAKE_DIR/calls"
case "$1 $2" in
"release download")
    n=$(cat "$FAKE_DIR/n" 2>/dev/null || echo 0); echo $((n+1)) > "$FAKE_DIR/n"
    if [ "$n" -lt "${FAKE_FAILS:-0}" ]; then echo "gh: HTTP 502 boom" >&2; exit 1; fi
    cp "$FAKE_TARBALL" "$PWD/pre-KEY.tar.gz" ;;
"release view")
    [ -n "${FAKE_LIST_FAIL:-}" ] && { echo "gh: HTTP 403 rate limit" >&2; exit 1; }
    printf '%s\n' ${FAKE_LISTING:-} ;;
esac
GH
chmod +x "$tmp/bin/gh"

fail=0
run() { # name expected-rc grep-pattern env...
    local name="$1" want="$2" pat="$3"; shift 3
    rm -rf "$tmp/fake" "$tmp/src/lib" "$tmp/src/include"; mkdir -p "$tmp/fake"
    out="$(env PATH="$tmp/bin:$PATH" FAKE_DIR="$tmp/fake" GH_TOKEN=x GITHUB_REPOSITORY=o/r \
        OPENCV_ASSET_RETRY_PAUSE=0 "$@" "$tmp/src/ci_release_asset.sh" "${MODE:-download}" pre macos libopencv2.a 2>&1)"
    rc=$?
    if [ "$rc" = "$want" ] && printf '%s' "$out" | grep -q -- "$pat"; then echo "ok   $name"
    else echo "FAIL $name (rc=$rc, wanted $want, pattern '$pat')"; echo "$out"; fail=1; fi
}
run "retry then success"   0 "restored"    FAKE_FAILS=1 FAKE_TARBALL="$tmp/good.tar.gz" FAKE_LISTING="$asset"
[ -f "$tmp/src/lib/macos/libopencv2.a" ] || { echo "FAIL restored files missing"; fail=1; }
run "persistent failure"   1 "HTTP 502 boom" FAKE_FAILS=99 FAKE_TARBALL="$tmp/good.tar.gz" FAKE_LISTING="$asset"
run "listing also failing" 1 "HTTP 403"      FAKE_FAILS=99 FAKE_LIST_FAIL=1 FAKE_TARBALL="$tmp/good.tar.gz"
run "missing asset"        3 "no $asset"     FAKE_FAILS=99 FAKE_TARBALL="$tmp/good.tar.gz" FAKE_LISTING="other.tar.gz"
run "corrupt tarball"      1 "did not unpack" FAKE_TARBALL="$tmp/bad.tar.gz" FAKE_LISTING="$asset"
[ ! -e "$tmp/src/lib" ] || { echo "FAIL corrupt tarball left files"; fail=1; }
MODE=exists run "exists: present" 0 "is in release" FAKE_LISTING="$asset"
MODE=exists run "exists: missing" 3 "no $asset"     FAKE_LISTING="other"
[ "$fail" = 0 ] && echo "PASS" || { echo "FAILED"; exit 1; }
