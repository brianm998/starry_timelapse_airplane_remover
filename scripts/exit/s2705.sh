#!/usr/bin/env bash
# s2705 exit check for task #2742: the KHT sources are back and the decision note exists.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
[ -f StarCpp/Sources/kht/kht.cpp ]
ls docs/decisions/2480-*.md >/dev/null
