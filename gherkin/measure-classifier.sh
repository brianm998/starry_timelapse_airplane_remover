#!/usr/bin/env bash
# Measures a classifier change against the Gherkin removal gate, for both classifiers on one build: the generated
# forests (`legacy`, STAR_CLASSIFIER=legacy) and the table models (`table`, STAR_CLASSIFIER unset). Run it before a
# model ships (decision 2162). It reproduces the cli features' verdicts: the verifier options are the ones
# cli/Tests/GherkinTests/CliFeatureRunner.swift passes (runVerifier, trailsRemoved, nothingElseChanged), and star runs with
# the CPU path like the Linux CI. Never fails on a measurement; exits non-zero only when something could not run.
#
# Usage: gherkin/measure-classifier.sh <out-dir>
# Needs: cli built (cli/.build/release/star, built AFTER any model files were put in
# StarCore/Sources/StarCore/Resources/Classifiers: they are bundled at build time), trail_tools built
# (trail_tools/.build/release/star-removal-verify), test data fetched (test_data/fetch.sh a7sii_10 a7sii_10_16bit).
# Output per run: <out>/<arm>/<case>/{star.log,verify.txt,report.json,verdict.txt}; the tables are printed at the end.
set -uo pipefail
out="$(mkdir -p "${1:?out dir}" && cd "$1" && pwd)"
repo="$(cd "$(dirname "$0")/.." && pwd)"
star="$repo/cli/.build/release/star"
verify="$repo/trail_tools/.build/release/star-removal-verify"
cache="${STAR_TEST_DATA:-$repo/.test-data}"
models="$repo/StarCore/Sources/StarCore/Resources/Classifiers"
[ -x "$star" ] && [ -x "$verify" ] || { echo "star or star-removal-verify is not built" >&2; exit 2; }
for ds in a7sii_10 a7sii_10_16bit; do
  [ -f "$cache/$ds/labels.json" ] || { echo "dataset $ds is not fetched: test_data/fetch.sh a7sii_10 a7sii_10_16bit" >&2; exit 2; }
done
command -v python3 >/dev/null || { echo "python3 is needed to read the reports" >&2; exit 2; }

export STAR_USE_GPU_FOR_MERGE=0
# Without a cap star budgets against all of the machine's memory, which on a very large one is far more than these runs
# need (over 40 GB was seen on a 256 GB Mac, against about 11 GB capped, with the same output).
export STAR_MEMORY_LIMIT_MB="${STAR_MEMORY_LIMIT_MB:-16384}"
cpu=(--no-use-gpu --no-use-gpu-for-sift --no-use-gpu-for-akaze)
# case name : dataset : clean method : tail of the verifier options (trailsRemoved / nothingElseChanged)
pins=(--pins "$repo/gherkin/removal-pins.json")
cases=(
  "selective-16bit-airplanes:a7sii_10_16bit:selective"
  "selective-16bit-unchanged-outside:a7sii_10_16bit:selective"
  "auto-jpeg-airplanes:a7sii_10:automatic:true"
  "auto-16bit-airplanes:a7sii_10_16bit:automatic:true"
)
failed=0
have_models=0
[ -f "$models/outlier_all.json" ] && [ -f "$models/outlier_isolated.json" ] && have_models=1

for arm in legacy table; do
  mkdir -p "$out/$arm"
  : > "$out/$arm/summary.tsv"
  if [ "$arm" = table ] && [ "$have_models" = 0 ]; then
    echo "table arm: no model files in $models (outlier_all.json, outlier_isolated.json): not measured" | tee "$out/$arm/not-measured.txt"
    continue
  fi
  for spec in "${cases[@]}"; do
    IFS=: read -r name ds m1 m2 <<< "$spec"
    method="$m1${m2:+:$m2}"
    run="$out/$arm/$name"; mkdir -p "$run"
    echo "=== $arm $name"
    work="$(mktemp -d)"; mkdir "$work/seq"
    cp "$cache/$ds"/*.jp*g "$cache/$ds"/*.tif "$work/seq/" 2>/dev/null
    # same as CliFeatureRunner.runStar: --language en -l info --keep-temp-files (-w for removal checks) -c <method> <input> <out>
    if [ "$arm" = legacy ]; then export STAR_CLASSIFIER=legacy; else unset STAR_CLASSIFIER; fi
    start=$(date +%s)
    "$star" --language en -l info --keep-temp-files -w -c "$method" "${cpu[@]}" "$work/seq" "$work/out" > "$run/star.log" 2>&1
    rc=$?
    echo "star exit $rc after $(( $(date +%s) - start )) s" | tee "$run/star.status"
    unset STAR_CLASSIFIER
    if [ "$rc" -ne 0 ]; then echo "star failed: $arm $name" >&2; failed=1; rm -rf "$work"; continue; fi
    if [ "$arm" = table ] && ! grep -aq "outlier classifiers: table models" "$run/star.log"; then
      echo "table arm: this build did not load the table models (rebuild the cli after adding them): not measured" | tee "$run/not-measured.txt"
      rm -rf "$work"; continue
    fi
    # framesDirectory: star-v-* subdirectory if there is one, else the output directory itself
    frames="$(ls -d "$work"/out/*star-v-* 2>/dev/null | head -1)"; frames="${frames:-$work/out}"
    # runVerifier's fixed options, then the case's own (trailsRemoved: --expect airplane=removed plus --pins-only|--aggregate and
    # --pins; nothingElseChanged: --unchanged-outside)
    vargs=(--input "$work/seq" --output "$frames" --labels "$cache/$ds/labels.json"
           --thresholds "$repo/gherkin/removal-thresholds.json" --clean-method "$method" --dataset "$ds"
           --report "$run/report.json" --crops "$run/crops" --skip-unmeasurable)
    case "$name" in
      selective-*-airplanes) vargs+=(--expect airplane=removed --pins-only "${pins[@]}");;
      auto-*-airplanes)      vargs+=(--expect airplane=removed --aggregate "${pins[@]}");;
      *-unchanged-outside)   vargs+=(--unchanged-outside);;
    esac
    "$verify" "${vargs[@]}" > "$run/verify.txt" 2>&1
    echo "verifier exit $?" >> "$run/verify.txt"
    python3 -I - "$run/report.json" "$name" "$arm" >> "$out/$arm/summary.tsv" <<'PY'
import json, sys
path, name, arm = sys.argv[1:]
try:
    r = json.load(open(path))
except Exception as e:
    print(f"{name}\t-\t-\t-\t-\tno report ({e})"); sys.exit(0)
s = r.get("summary", {})
pins = f"{s.get('pinsChecked', '-')}/{s.get('pinsFailed', '-')}" if "pinsChecked" in s and s.get("pinsChecked") else "-"
frac = s.get("passFraction"); frac = f"{frac:.3f}" if isinstance(frac, (int, float)) else "-"
area = r.get("collateralArea") if r.get("collateralStatus") else None
outside = f"{area} / 25000" if area is not None else "-"
bad = []
if s.get("pinsFailed"): bad.append("pins failed")
if r.get("collateralStatus") == "fail": bad.append("outside-trail change")
if r.get("starsStatus") == "fail": bad.append("stars")
if not s.get("pinsChecked") and area is None and "airplanes" in name: bad.append("no pins checked")
print(f"{name}\t{pins}\t{frac}\t{outside}\t{'FAIL: ' + ', '.join(bad) if bad else 'pass'}")
PY
    rm -rf "$work"
  done
done

for arm in legacy table; do
  echo
  echo "== arm: $arm"
  if [ -f "$out/$arm/not-measured.txt" ]; then echo "not measured: $(cat "$out/$arm/not-measured.txt")"; continue; fi
  { printf 'case\tpins checked/failed\tpass fraction\toutside-trail px / limit\tverdict\n'; cat "$out/$arm/summary.tsv"; } | column -t -s "$(printf '\t')"
  for f in "$out/$arm"/*/not-measured.txt; do [ -f "$f" ] && echo "not measured: $(cat "$f")"; done
done
exit $failed
