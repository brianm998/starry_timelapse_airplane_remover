# 2349: stamp prebuilt libraries with their cache key

Release scripts reused any existing OpenCV / StarDecisionTrees library whatever sources built it. Builds now write
`CACHE_KEY` next to the library and the scripts rebuild on a missing or different stamp. CI caches miss once, then
carry the stamp.
