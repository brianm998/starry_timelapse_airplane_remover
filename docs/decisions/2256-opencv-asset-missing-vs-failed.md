# 2256 — A failed prebuilt-OpenCV download is not a missing asset

Decision: `ci_release_asset.sh` separates "missing" (exit 3) from "failed" (exit 1). Only "missing" triggers the
source build, which is uploaded right after it in the same step so an 1800 s cancel does not lose it.
Why: the old `2>/dev/null` plus a catch-all fallback turned transient download errors into a 25-minute build that the
test time limit then cancelled (batch #1446, 2026-12-11). A corrupt tarball fails the step rather than rebuilding.
The script is not in `cache_key.sh`'s digest, so no cache is invalidated.
