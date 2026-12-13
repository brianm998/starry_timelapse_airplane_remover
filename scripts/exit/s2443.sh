#!/usr/bin/env bash
# s2443 exit check for task #2437: the blob id cap keeps the largest 65,534 blobs with unique ids, OutlierGroups.add does
# not overflow UInt16 ids, the new warning kind is classified and titled, and every catalogue carries its keys.
# CPU merge only; no star run.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"
python3 i18n/check.py
cd StarCore
swift test --disable-build-manifest-caching \
  --filter 'BlobIdLimitTests|OutlierGroupsAddTests|StarWarningsTests|PassingConditionTests|RunMarkerTests'
echo "s2443 OK: blob ids capped, re-detect allocates free ids, tooManyBlobs warning classified and translated"
