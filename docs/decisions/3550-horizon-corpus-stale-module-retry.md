# 3550: recover from a stale .pcm by one clean rebuild

The persistent horizon-corpus build tree can keep an explicit precompiled module built from a header
that has since changed, and the next build fails.

Chosen: `run_eval.sh` retries once, from a clean `.build`, only when the output names the error.

Rejected:
- Hashing the StarCpp headers into the cache key: misses other header sources (kht, OpenCV, wgpu,
  StarDecisionTrees) and makes a cold tree for every header change.
- Removing `SwiftExplicitPrecompiledModules`: depends on the toolchain's `.build` layout.

Cost: one failed build plus a clean rebuild, only when the error happens.
