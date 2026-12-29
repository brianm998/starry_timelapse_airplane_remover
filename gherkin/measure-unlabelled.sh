#!/usr/bin/env bash
# Collects every unchanged-outside component of 300 px or more that star leaves outside the labels on a7sii_10_16bit
# (selective, CPU path), for two classifier configurations, so missing trails can be labelled (task #2473):
#   legacy: the generated forests (STAR_CLASSIFIER=legacy) with the repo's own cli build
#   tables: the table models from commit e9a89b2bb, which are bundled at build time, so they need a separate cli build
# Never fails on a measurement; exits non-zero only when something could not run.
#
# Usage: TABLES_STAR=<path to a cli built in a scratch copy> gherkin/measure-unlabelled.sh <out-dir>
#   Scratch build for TABLES_STAR (never commit the models):
#     git worktree add /tmp/scratch-tables HEAD && cd /tmp/scratch-tables
#     git show e9a89b2bb:StarCore/Sources/StarCore/Resources/Classifiers/outlier_all.json      > StarCore/Sources/StarCore/Resources/Classifiers/outlier_all.json
#     git show e9a89b2bb:StarCore/Sources/StarCore/Resources/Classifiers/outlier_isolated.json > StarCore/Sources/StarCore/Resources/Classifiers/outlier_isolated.json
#     (cd cli && swift build -c release)   # TABLES_STAR=/tmp/scratch-tables/cli/.build/release/star
#   Without TABLES_STAR only the legacy arm runs.
# Needs: cli built (cli/.build/release/star), trail_tools built (trail_tools/.build/release/star-removal-verify), test data
# fetched (test_data/fetch.sh a7sii_10_16bit).
# Output: <out>/<arm>/{star.log,verify.txt,report.json,crops/}, then <out>/candidates.{json,md} from
# gherkin/unlabelled-components.py. Review the crops by eye; label only real trails (test_data/README.md).
set -uo pipefail
out="$(mkdir -p "${1:?out dir}" && cd "$1" && pwd)"
repo="$(cd "$(dirname "$0")/.." && pwd)"
star="$repo/cli/.build/release/star"
verify="$repo/trail_tools/.build/release/star-removal-verify"
cache="${STAR_TEST_DATA:-$repo/.test-data}"
models="StarCore/Sources/StarCore/Resources/Classifiers"
ds=a7sii_10_16bit
[ -x "$star" ] && [ -x "$verify" ] || { echo "star or star-removal-verify is not built" >&2; exit 2; }
[ -f "$cache/$ds/labels.json" ] || { echo "dataset $ds is not fetched: test_data/fetch.sh $ds" >&2; exit 2; }
# the models must never be committed: refuse when git sees any in this checkout
if [ -n "$(git -C "$repo" status --porcelain -- "$models" 2>/dev/null)" ] || \
   [ -n "$(git -C "$repo" ls-files -- "$models/outlier_all.json" "$models/outlier_isolated.json")" ]; then
  echo "table models are staged, modified or tracked under $models: build the tables arm in a scratch worktree instead" >&2
  exit 2
fi

export STAR_USE_GPU_FOR_MERGE=0
# Holds star on a very large machine well under all of its memory (README.md); a value already set wins.
export STAR_MEMORY_LIMIT_MB="${STAR_MEMORY_LIMIT_MB:-16384}"
cpu=(--no-use-gpu --no-use-gpu-for-sift --no-use-gpu-for-akaze)
failed=0; reports=()
for arm in legacy tables; do
  bin="$star"
  if [ "$arm" = tables ]; then
    bin="${TABLES_STAR:-}"
    [ -n "$bin" ] && [ -x "$bin" ] || { echo "tables arm skipped: TABLES_STAR is not set to a built cli"; continue; }
  fi
  run="$out/$arm"; mkdir -p "$run"
  echo "=== $arm"
  work="$(mktemp -d)"; mkdir "$work/seq"
  cp "$cache/$ds"/*.tif "$work/seq/" 2>/dev/null
  if [ "$arm" = legacy ]; then export STAR_CLASSIFIER=legacy; else unset STAR_CLASSIFIER; fi
  start=$(date +%s)
  "$bin" --language en -l info --keep-temp-files -w -c selective "${cpu[@]}" "$work/seq" "$work/out" > "$run/star.log" 2>&1
  rc=$?
  unset STAR_CLASSIFIER
  echo "star exit $rc after $(( $(date +%s) - start )) s" | tee "$run/star.status"
  if [ "$rc" -ne 0 ]; then echo "star failed: $arm" >&2; failed=1; rm -rf "$work"; continue; fi
  if [ "$arm" = tables ] && ! grep -aq "outlier classifiers: table models" "$run/star.log"; then
    echo "tables arm: that cli did not load the table models: not measured" >&2; failed=1; rm -rf "$work"; continue
  fi
  frames="$(ls -d "$work"/out/*star-v-* 2>/dev/null | head -1)"; frames="${frames:-$work/out}"
  "$verify" --input "$work/seq" --output "$frames" --labels "$cache/$ds/labels.json" \
    --thresholds "$repo/gherkin/removal-thresholds.json" --clean-method selective --dataset "$ds" \
    --unchanged-outside --collateral-crops-min-area 300 --report-only \
    --report "$run/report.json" --crops "$run/crops" > "$run/verify.txt" 2>&1 || { echo "verifier failed: $arm" >&2; failed=1; }
  [ -f "$run/report.json" ] && reports+=("$arm=$run/report.json")
  rm -rf "$work"
done
[ "${#reports[@]}" -gt 0 ] || { echo "no report was produced" >&2; exit 1; }
(cd "$out" && python3 -I "$repo/gherkin/unlabelled-components.py" --out "$out" "${reports[@]}") || failed=1
cat "$out/candidates.md" 2>/dev/null
exit $failed
