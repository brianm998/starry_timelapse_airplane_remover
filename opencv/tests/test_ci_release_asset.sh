#!/bin/bash
# Tests opencv/ci_release_asset.sh download/upload rules with a stub gh. Builds nothing.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1 (got $2, want $3)"; fail=1; fi; }

# a copy of the script dir, so the test can edit prebuilt-sha256.txt
w="$tmp/opencv"; mkdir -p "$w" "$tmp/bin" "$tmp/fix/lib/linux" "$tmp/fix/include"
cp "$here/ci_release_asset.sh" "$here/cache_key.sh" "$w/"
cp "$here/build.sh" "$here/release.sh" "$w/" 2>/dev/null || true
touch "$tmp/fix/lib/linux/libopencv2.a" "$tmp/fix/include/x.h"
(cd "$tmp/fix" && tar -czf "$tmp/fixture.tar.gz" lib include)

cat > "$tmp/bin/gh" <<STUB
#!/bin/bash
echo "gh \$*" >> "$tmp/gh.log"
if [ "\$1 \$2" = "release download" ]; then cp "$tmp/fixture.tar.gz" "./\$(echo "\$*" | sed 's/.*--pattern \([^ ]*\).*/\1/')"; fi
exit 0
STUB
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH" GITHUB_REPOSITORY=o/r GH_TOKEN=x

asset="opencv-linux-$(cd "$w" && ./cache_key.sh).tar.gz"
good=$(shasum -a 256 "$tmp/fixture.tar.gz" | cut -d' ' -f1)
run() { (cd "$w" && "$@" >"$tmp/out" 2>&1); echo $?; }

echo "# comment" > "$w/prebuilt-sha256.txt"
check "download: unlisted asset rejected" "$(run ./ci_release_asset.sh download opencv-linux linux libopencv2.a)" 3
grep -q "not recorded" "$tmp/out"; check "download: unlisted message" $? 0

echo "$(printf '0%.0s' $(seq 64))  $asset" > "$w/prebuilt-sha256.txt"
check "download: wrong hash rejected" "$(run ./ci_release_asset.sh download opencv-linux linux libopencv2.a)" 3
grep -q "$good" "$tmp/out"; check "download: mismatch prints both hashes" $? 0

echo "$good  $asset" > "$w/prebuilt-sha256.txt"
check "download: listed asset accepted" "$(run ./ci_release_asset.sh download opencv-linux linux libopencv2.a)" 0
[ -f "$w/lib/linux/libopencv2.a" ]; check "download: restored" $? 0

mkdir -p "$w/lib/linux"; touch "$w/lib/linux/libopencv2.a" "$w/include.keep"; mkdir -p "$w/include"
for ctx in "refs/heads/feature push" "refs/pull/1/merge pull_request" "refs/tags/v1 push" "refs/heads/develop pull_request"; do
    set -- $ctx
    : > "$tmp/gh.log"
    r=$(cd "$w" && GITHUB_REF=$1 GITHUB_EVENT_NAME=$2 ./ci_release_asset.sh upload opencv-linux linux libopencv2.a >"$tmp/out" 2>&1; echo $?)
    check "upload refused: $1 $2" "$r" 1
    grep -q "release upload" "$tmp/gh.log"; check "upload refused: gh not called ($1 $2)" $? 1
done
r=$(cd "$w" && GITHUB_REF=refs/heads/develop GITHUB_EVENT_NAME=push ./ci_release_asset.sh upload opencv-linux linux libopencv2.a >"$tmp/out" 2>&1; echo $?)
check "upload: develop push allowed" "$r" 0
grep -qE "^::notice::record in opencv/prebuilt-sha256.txt: [0-9a-f]{64}  $asset\$" "$tmp/out"; check "upload: prints hash line" $? 0
exit $fail
