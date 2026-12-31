#!/usr/bin/env bash
# s4852 manual run for task #4863: the s4760 refit again, with the sky persistence features (decision 4605) and the
# leave-one-sequence-out decision threshold (decision 4513). Run by the owner on pronghorn. CPU merge only.
# usage: scripts/exit/s4852-manual.sh            (WORK=<dir> SOURCE=<dir> override the defaults)
# Resumable: run it again after any stop. Ends with "VERDICT: PASS" or "VERDICT: FAIL" (also in $WORK/RESULT.txt);
# the models stay in $WORK/model and are not committed.
set -euo pipefail
export WORK="${WORK:-/Volumes/qp/star-refit-4852}"
export PAD=20 CHUNK=200   # the features look up to 20 frames away, which must be in the chunk's run
export COMPARE_ARGS=--leave-one-out
export CHECK_SKY=1
exec "$(dirname "$0")/s4760-manual.sh"
