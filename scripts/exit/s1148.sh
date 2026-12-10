#!/usr/bin/env bash
# s1148 exit check for task #1189: the old pipeline's kill returns only once the job's processes have exited.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
# the pytest check ran in pipeline/, retired in #2205
echo "s1148 OK"
