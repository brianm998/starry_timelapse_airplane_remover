#!/usr/bin/env bash
# Usage: spike_upload.sh RELAY_URL [size_mb=1024]; env GITHUB_TOKEN, GITHUB_OWNER (never printed).
set -euo pipefail
PATH=/usr/bin:/bin:$PATH  # MacPorts curl 7.46 on this Mac lacks working TLS roots
relay=${1:?relay url}; mb=${2:-1024}
: "${GITHUB_TOKEN:?}" "${GITHUB_OWNER:?}"
repo=star-horizon-test-data
d=$(mktemp -d); id=""
cleanup() {
  if [ -n "$id" ]; then
    rid=$(curl -s -H "Authorization: Bearer $GITHUB_TOKEN" "https://api.github.com/repos/$GITHUB_OWNER/$repo/releases?per_page=100" |
      python3 -I -c "import sys,json;print(next((r['id'] for r in json.load(sys.stdin) if r['tag_name']=='incoming-$id'),''))")
    [ -n "$rid" ] && curl -s -X DELETE -H "Authorization: Bearer $GITHUB_TOKEN" "https://api.github.com/repos/$GITHUB_OWNER/$repo/releases/$rid" >/dev/null
    curl -s -X DELETE -H "Authorization: Bearer $GITHUB_TOKEN" "https://api.github.com/repos/$GITHUB_OWNER/$repo/git/refs/tags/incoming-$id" >/dev/null || true
  fi
  rm -rf "$d"
}
trap cleanup EXIT
dd if=/dev/urandom of="$d/src.bin" bs=1048576 count="$mb" 2>/dev/null
src=$(shasum -a 256 "$d/src.bin" | awk '{print $1}')
mkdir "$d/parts"; split -b 90m "$d/src.bin" "$d/parts/p."
id=$(curl -sS -f -X POST "$relay/v1/submissions" | python3 -I -c "import sys,json;print(json.load(sys.stdin)['id'])")
echo "submission $id"
n=0
for p in "$d"/parts/p.*; do
  out=$(curl -sS -o /dev/null -w '%{http_code} %{time_total}' -X PUT -H 'Content-Type: application/octet-stream' \
    --data-binary @"$p" "$relay/v1/submissions/$id/parts/$n?name=src.bin")
  echo "part $n http/seconds: $out"
  case "$out" in 200*) ;; *) echo "part $n failed" >&2; exit 1;; esac
  n=$((n+1))
done
curl -sf -X POST "$relay/v1/submissions/$id/complete" >"$d/complete.json"
: >"$d/re.bin"
i=0
while [ "$i" -lt "$n" ]; do
  curl -sfL -H "Authorization: Bearer $GITHUB_TOKEN" -H 'Accept: application/octet-stream' \
    "https://api.github.com/repos/$GITHUB_OWNER/$repo/releases/assets/$(python3 -I -c "
import sys,json
print(next(a['id'] for a in json.load(open('$d/complete.json'))['assets'] if a['name']=='src.bin.part$i'))" 2>/dev/null || true)" >>"$d/re.bin"
  i=$((i+1))
done
echo "source sha256:      $src"
re=$(shasum -a 256 "$d/re.bin" | awk '{print $1}')
echo "reassembled sha256: $re"
[ "$src" = "$re" ]
