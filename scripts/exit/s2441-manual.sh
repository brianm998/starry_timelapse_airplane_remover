#!/usr/bin/env bash
# s2441 manual measurement for task #2475: why the table "all" model scores the blob over pin 00090-1 at -0.12 on
# JPEG frames but removes it on 16-bit frames. Run on marmot (heavy; CPU merge only). The models are copied in
# for the run and must NOT be committed: the script removes them again.
# usage: s2441-manual.sh <jpeg-input-dir> <tiff16-input-dir> <out-dir>
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
jpeg="$1"; bit16="$2"; out="$3"
repo="$(git rev-parse --show-toplevel)"
res="$repo/StarCore/Sources/StarCore/Resources/Classifiers"
trap 'rm -f "$res/outlier_all.json" "$res/outlier_isolated.json"' EXIT
for f in outlier_all outlier_isolated; do
  git show "e9a89b2bb:StarCore/Sources/StarCore/Resources/Classifiers/$f.json" > "$res/$f.json"
done
"$repo/.mason/scripts/link-artifacts.sh"
(cd "$repo/cli" && mason run --needs compile -- swift build -c release)
mkdir -p "$out"
for kind in jpeg bit16; do
  src="$jpeg"; [ "$kind" = bit16 ] && src="$bit16"
  rm -rf "${out:?}/$kind" && cp -R "$src" "$out/$kind"     # fresh input dir per run
  (cd "$out/$kind" && "$repo/cli/.build/release/star" --no-use-gpu -c automatic:true -w -W --keep-temp-files .)
done
# Then, per run: star_temp_*/outliers/<LRT_00090 index>/ holds the outlier CSV (35 features per blob) and the paint
# data file (decision). Find the blob(s) overlapping pin 00090-1 (gherkin/removal-pins.json), compare pixel sets
# (IoU), size and the 35 features between runs, then compute per-tree leaf contributions of outlier_all.json for
# both vectors and flip features one at a time from JPEG to 16-bit to find the one that crosses 0.
