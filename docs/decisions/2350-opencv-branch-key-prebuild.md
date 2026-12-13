# 2350 — OpenCV for a changed cache key is built once in its own job

Context: a task changing opencv/build.sh or release.sh changes the key; no asset exists until it lands on develop
(#2466 limits uploads to develop pushes), so every macOS run built OpenCV (19-23 min) inside the test limit.

Decision: a separate `opencv` job builds it once into a second pre-release, `opencv-branch-prebuilt`, with a `.sha256`
sidecar (the key is new, so prebuilt-sha256.txt cannot list it). actions/cache was rejected: mason-run snapshots are on
a different ref per run, and caches are visible only within a ref. The develop-only rule of `opencv-prebuilt` is unchanged.

Consequence: concurrent first runs of one key may both build; the later upload overwrites harmlessly.
