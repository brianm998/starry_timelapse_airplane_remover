#!/usr/bin/env bash
# s1406 real-corpus check (owner's Mac only): `ingest review` renders the p0 imports.
# Read-only on the corpus: overlays and review.html go to a temporary directory, which is kept.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
root="${STAR_HORIZON_CORPUS:-/mammoth/star_horizon_test_data}"
[ -d "$root/incoming" ] || { echo "corpus root missing: $root" >&2; exit 1; }
out="$(mktemp -d "${TMPDIR:-/tmp}/s1406-review.XXXXXX")"
swift run -c release --disable-build-manifest-caching --package-path horizon_test_bench \
  horizon_test_bench ingest review --root "$root" --out "$out"
count=0
for dir in "$root"/incoming/p0-*; do
  [ -d "$dir" ] || continue
  id="$(basename "$dir")"
  grep -qF "<td>$id</td>" "$out/review.html" || { echo "missing from review.html: $id" >&2; exit 1; }
  ls "$out/$id/review/"*.png >/dev/null || { echo "no overlays: $id" >&2; exit 1; }
  count=$((count + 1))
done
[ "$count" -gt 0 ] || { echo "no p0 imports under $root/incoming" >&2; exit 1; }
echo "s1406-real: $count p0 imports rendered in $out/review.html"
