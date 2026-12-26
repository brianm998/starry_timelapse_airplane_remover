#!/usr/bin/env bash
# s3983 exit check for task #3963: shards.py streams each shard's lines and kills, names and reds a silent one.
# Fake shards only: no Swift build, no star run.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
python3 -B .mason/scripts/test_shards.py
echo "s3983 OK"
