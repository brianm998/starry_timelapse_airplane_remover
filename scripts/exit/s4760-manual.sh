#!/usr/bin/env bash
# s4760 manual run for task #4554: refit the trail classifier on today's blobs and features, compare it with the
# forests held out by whole sequence, and run the removal gate. Run by the owner on pronghorn. CPU merge only.
# usage: scripts/exit/s4760-manual.sh            (WORK=<dir> CHUNK=<frames> PAD=<frames> SOURCE=<dir> override the
#        defaults; COMPARE_ARGS goes to compare_forests.py compare; CHECK_SKY=1 stops after a chunk whose features
#        hold no sky persistence value)
# Resumable: run it again after any stop. SOURCE is only read. Intermediates are deleted after each chunk.
# Ends with "VERDICT: PASS" or "VERDICT: FAIL" (also in $WORK/RESULT.txt); the models stay in $WORK/model and are
# not committed: the Classifiers directory is left as it was.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0 MASON_REMOTE_SHIM=off LC_ALL=C
refit_memory="${STAR_MEMORY_LIMIT_MB:-65536}"   # the gate scripts keep their own cap

SOURCE="${SOURCE:-/mnt/branch/star_validated}"
WORK="${WORK:-/Volumes/qp/star-refit-4760}"
CHUNK="${CHUNK:-100}"   # frames per star run; a stop costs at most one chunk
PAD="${PAD:-3}"         # extra frames of context on both sides of a chunk, not collected
SEQUENCES="LRT_02_18_2023-a7sii-2 LRT_03_16_2024-fx3-2 LRT_07_15_2023-a7riiia-2 LRT_12_22_2022-a9-2"
SUFFIX="-aurora-topaz"
LABEL_SUFFIX="-aurora-topaz-star-v-0_7_0-strong"

repo="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
cd "$repo"
res="$repo/StarCore/Sources/StarCore/Resources/Classifiers"
trainer="$repo/decision_tree_generator/trainer"
# MASON_BIN, STAR_BIN and STOP_BEFORE_GATE=1 are for trying the script with stand-ins.
mason="${MASON_BIN:-$HOME/.config/mason/bin/mason}"
star="${STAR_BIN:-$repo/cli/.build/release/star}"
die() { echo "s4760: $*" >&2; exit 1; }
heavy() { "$mason" run --needs test-suite --exclusive -- "$@"; }

[ -x "$mason" ] || die "no $mason"
command -v uv >/dev/null || die "uv is not on PATH"
[ -d "$SOURCE" ] || die "$SOURCE is not mounted"
mkdir -p "$WORK"
free=$(df -g "$WORK" | awk 'NR==2 {print $4}')
[ "$free" -ge "${MIN_FREE_GB:-600}" ] || die "$WORK has ${free} GB free, need ${MIN_FREE_GB:-600}"
if [ -e "$res/outlier_all.json" ] || [ -e "$res/outlier_isolated.json" ]; then
  # left by a gate that was killed; they are never committed by this script
  git ls-files --error-unmatch "$res/outlier_all.json" >/dev/null 2>&1 && die "models are already committed"
  rm -f "$res/outlier_all.json" "$res/outlier_isolated.json"
fi

export UV_PROJECT_ENVIRONMENT="$WORK/venv" UV_PYTHON="${UV_PYTHON:-3.12}"
py() { (cd "$trainer" && uv run --frozen python "$@"); }
py -c 'import lightgbm, polars, sklearn' || die "the trainer's python does not import (libomp: brew install libomp)"

"$repo/.mason/scripts/link-artifacts.sh"

# --- 1. features and forest decisions, one sequence at a time -------------------------------------------------
# A collected tree is only usable if every chunk was made by the same StarCore.
code="$(git rev-parse HEAD:StarCore HEAD:cli HEAD:StarCpp HEAD:StarDecisionTrees 2>/dev/null | tr '\n' ' ')"
if [ -f "$WORK/code" ]; then
  [ "$(cat "$WORK/code")" = "$code" ] || die "StarCore or the cli changed since $WORK was started: use a new WORK"
else
  echo "$code" > "$WORK/code"
  echo "$CHUNK" > "$WORK/chunk"
  echo "$PAD" > "$WORK/pad"
fi
[ "$(cat "$WORK/chunk")" = "$CHUNK" ] || die "$WORK was started with CHUNK=$(cat "$WORK/chunk")"
used_pad="$(cat "$WORK/pad" 2>/dev/null || echo 3)"
[ "$used_pad" = "$PAD" ] || die "$WORK was started with PAD=$used_pad"

built=0
build_legacy_cli() {
  [ "$built" = 1 ] || [ -n "${STAR_BIN:-}" ] && return 0
  (cd cli && "$mason" run --needs compile -- swift build -c release)
  built=1
}

runs=(); sizes=()
for short in $SEQUENCES; do
  src="$SOURCE/$short$SUFFIX"
  name="$short$LABEL_SUFFIX"    # overlap_table.py finds the labels as <name>-outliers
  list="$WORK/$short.frames"
  if [ ! -s "$list" ]; then
    find "$src" -maxdepth 1 -type f ! -name '.*' \( -iname '*.tif' -o -iname '*.tiff' -o -iname '*.jpg' \) \
      | sort > "$list.partial"
    mv "$list.partial" "$list"
  fi
  n=$(wc -l < "$list" | tr -d ' ')
  [ "$n" -gt 0 ] || die "no frames in $src"
  dims="$(sips -g pixelWidth -g pixelHeight "$(head -1 "$list")" \
    | awk '/pixelWidth/ {w=$2} /pixelHeight/ {h=$2} END {print w "x" h}')"
  collected="$WORK/collected/$short"
  runs+=(--run "$name=$collected"); sizes+=(--size "$name=$dims")
  mkdir -p "$collected/outliers" "$WORK/done" "$WORK/logs"
  start=0
  while [ "$start" -lt "$n" ]; do
    end=$((start + CHUNK)); [ "$end" -gt "$n" ] && end=$n
    mark="$WORK/done/$short-$start"
    if [ ! -f "$mark" ]; then
      lo=$((start - PAD)); [ "$lo" -lt 0 ] && lo=0
      hi=$((end + PAD)); [ "$hi" -gt "$n" ] && hi=$n
      echo "=== $short frames $start..$((end - 1)) of $n ($(date))"
      build_legacy_cli
      chunk="$WORK/chunk-run"
      rm -rf "${chunk:?}"
      mkdir -p "$chunk/$short$SUFFIX" "$chunk/out"
      sed -n "$((lo + 1)),${hi}p" "$list" | while IFS= read -r f; do cp -X "$f" "$chunk/$short$SUFFIX/" </dev/null; done
      log="$WORK/logs/$short-$start.log"
      heavy env STAR_CLASSIFIER=legacy STAR_MEMORY_LIMIT_MB="$refit_memory" "$star" -c selective -w -W -s --keep-temp-files -l info \
        --no-use-gpu --no-use-gpu-for-sift --no-use-gpu-for-akaze \
        -o "$chunk/out" "$chunk/$short$SUFFIX" > "$log" 2>&1 || die "star failed, see $log"
      temp="$(find "$chunk/out" -maxdepth 2 -type d -name 'star_temp_*' | head -1)"
      [ -n "$temp" ] || die "no star_temp directory under $chunk/out"
      missing=""
      g=$start
      while [ "$g" -lt "$end" ]; do
        from="$temp/outliers/$((g - lo))"
        if [ -f "$from/outlier_data.csv" ]; then
          rm -rf "${collected:?}/outliers/$g"; mkdir -p "$collected/outliers/$g"
          for f in outliers.bin dust.bin outlier_data.csv OutlierGroupPaintData.json; do
            if [ -f "$from/$f" ]; then cp "$from/$f" "$collected/outliers/$g/$f"; fi
          done
        else
          missing="$missing $g"
        fi
        g=$((g + 1))
      done
      if [ -n "$missing" ] && [ "${ALLOW_MISSING:-0}" != 1 ]; then
        die "no feature file for frames$missing (log $log); ALLOW_MISSING=1 to go on without them"
      fi
      # a run that worked out no sky persistence would only show it hours later, as two constant columns
      if [ "${CHECK_SKY:-0}" = 1 ]; then
        cat "$collected"/outliers/*/outlier_data.csv \
          | awk -F, 'NF == 53 && $52 + 0 >= 0 {found = 1} END {exit !found}' \
          || die "no frame of $short up to $((end - 1)) has a sky persistence value (log $log)"
      fi
      rm -rf "${chunk:?}"
      touch "$mark"
    fi
    start=$end
  done
done

# --- 2. table, refit with whole sequences held out, comparison ------------------------------------------------
table="$WORK/labelled.csv"
model="$WORK/model"
py compare_forests.py prepare "${runs[@]}" "${sizes[@]}" --labels "$SOURCE" --out "$table" | tee "$WORK/table.txt"
heavy bash -c 'cd "$1" && shift && uv run --frozen python train.py "$@"' _ "$trainer" --table "$table" --out-dir "$model"
held_out=PASS
rm -f "$WORK/compare.md"
# COMPARE_ARGS is split into words on purpose
py compare_forests.py compare --table "$table" "${runs[@]}" --model-dir "$model" --out "$WORK/compare.md" \
  ${COMPARE_ARGS:-} \
  || held_out=FAIL
[ -f "$WORK/compare.md" ] || die "the comparison did not run"

[ "${STOP_BEFORE_GATE:-0}" = 1 ] && { echo "held out: $held_out"; exit 0; }

# --- 3. removal gate, with the refit models built into the cli ------------------------------------------------
gate="$WORK/gate"
rm -rf "${gate:?}"; mkdir -p "$gate"
trap 'rm -f "$res/outlier_all.json" "$res/outlier_isolated.json"' EXIT
cp "$model/outlier_all.json" "$model/outlier_isolated.json" "$res/"
(cd cli && "$mason" run --needs compile -- swift build -c release)
(cd trail_tools && "$mason" run --needs compile -- swift build -c release)
PATH="/usr/bin:$PATH" test_data/fetch.sh a7sii_10 a7sii_10_16bit   # an older curl lacks --retry-all-errors
heavy gherkin/measure-classifier.sh "$gate/classifier" | tee "$gate/classifier.txt" || die "measure-classifier.sh failed"
for arm in legacy table; do
  classifier=""; [ "$arm" = legacy ] && classifier=legacy
  heavy env STAR_CLASSIFIER="$classifier" MEASURE_TEMP=1 gherkin/measure-removal.sh macos "$gate/removal-$arm" \
    || die "measure-removal.sh failed ($arm)"
  rm -rf "$gate/removal-$arm"/*/temp
done

# star logs its classifier choice while the async log handler may not be installed yet, so the line is sometimes
# lost. Such a run is made again; the first one is kept and its pins still count.
for try in 1 2 3; do
  lost="$(grep -L 'outlier classifiers:' "$gate"/removal-table/*/star.log || true)"
  [ -n "$lost" ] || break
  for log in $(cd "$gate/removal-table" && grep -L 'outlier classifiers:' */star.log); do
    name="${log%/star.log}"
    echo "=== $name: no classifier line in star.log, running it again"
    mkdir -p "$gate/removal-table-lost"
    mv "$gate/removal-table/$name" "$gate/removal-table-lost/$name-$try"
    rm -rf "${gate:?}/rerun"   # the filter is a substring: only the run asked for is taken from here
    heavy env STAR_CLASSIFIER= MEASURE_TEMP=1 MEASURE_FILTER="$name" gherkin/measure-removal.sh macos "$gate/rerun" \
      || die "measure-removal.sh failed ($name again)"
    rm -rf "$gate/rerun"/*/temp
    mv "$gate/rerun/$name" "$gate/removal-table/$name"
  done
done

# --- verdict ---------------------------------------------------------------------------------------------------
set +e
{
  echo "code: $(git rev-parse --short HEAD)"
  cat "$WORK/table.txt"
  echo
  cat "$WORK/compare.md"
  echo
  cat "$WORK"/logs/*.log | awk '
    match($0, /sky persistence of [0-9]+ groups took [0-9.]+/) {
      split(substr($0, RSTART, RLENGTH), w, " "); frames++; groups += w[4]; seconds += w[7] }
    END { if (frames) printf "sky persistence: %d frames, %.0f groups and %.2f seconds per frame\n\n",
                             frames, groups / frames, seconds / frames }'
  cat "$gate/classifier.txt"
  echo
  python3 -I - "$gate" "$held_out" <<'PY'
import glob, json, os, sys
gate, held_out = sys.argv[1:]
reasons = [] if held_out == "PASS" else ["held-out precision or recall does not beat the forests"]
rows = [l.rstrip("\n").split("\t") for l in open(f"{gate}/classifier/table/summary.tsv")]
if len(rows) != 4 or any(r[-1] != "pass" for r in rows):
    reasons.append(f"measure-classifier.sh table arm: {len(rows)} of 4 cases, "
                   + "; ".join(f"{r[0]} {r[-1]}" for r in rows if r[-1] != "pass"))
for arm in ("legacy", "table"):
    print(f"measure-removal.sh, {arm}: run, pins checked/failed, changed outside trails")
    checked = 0
    for d in sorted(glob.glob(f"{gate}/removal-{arm}/*/")):
        name = os.path.basename(d.rstrip("/"))
        try:
            r = json.load(open(d + "report.json"))
        except Exception as e:
            print(f"  {name} no report ({e})")
            if arm == "table": reasons.append(f"{name}: no report")
            continue
        s = r.get("summary", {})
        failed = s.get("pinsFailed", 0)
        checked += s.get("pinsChecked", 0)
        print(f"  {name} {s.get('pinsChecked', 0)}/{failed} {r.get('collateralArea', '-') if r.get('collateralStatus') else '-'}")
        if arm == "table":
            if failed: reasons.append(f"{name}: {failed} pins failed")
            log = open(d + "star.log", errors="replace").read()
            if "outlier classifiers: table models" not in log: reasons.append(f"{name}: the refit models were not loaded")
    if arm == "table" and not checked: reasons.append("measure-removal.sh checked no pins")
for d in sorted(glob.glob(f"{gate}/removal-table-lost/*/")):
    name = os.path.basename(d.rstrip("/"))
    try:
        failed = json.load(open(d + "report.json")).get("summary", {}).get("pinsFailed", 0)
    except Exception:
        failed = "unknown"
    if failed: reasons.append(f"{name} (run again for its log line): {failed} pins failed")
print()
for r in reasons: print("FAIL: " + r)
print("VERDICT: " + ("FAIL" if reasons else "PASS"))
PY
} > "$WORK/RESULT.txt" 2>&1
set -e
cat "$WORK/RESULT.txt"
grep -q '^VERDICT: ' "$WORK/RESULT.txt" || die "no verdict, see $WORK/RESULT.txt"
