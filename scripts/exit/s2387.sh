#!/usr/bin/env bash
# s2387 exit check for task #2305: the table classifier models are gone and the Classifiers resource dir remains.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
d=StarCore/Sources/StarCore/Resources/Classifiers
[ -f "$d/README.md" ]
[ ! -e "$d/outlier_all.json" ] && [ ! -e "$d/outlier_isolated.json" ]
