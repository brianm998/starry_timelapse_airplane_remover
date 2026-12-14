# StarDecisionTrees

`release.sh` builds the release static library into `lib/release/<os>/` and writes `CACHE_KEY` beside it: the
`cache_key.sh` digest of `Package.swift`, `release.sh`, `makeList.pl` and `Sources/**/*.swift` (the inputs CI keys
its cache on). The `release_*.sh` scripts rebuild a prebuilt library whose stamp is missing or differs.
