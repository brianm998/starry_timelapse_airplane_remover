# 3506: a frame whose method switch failed rests at outlierProcessingComplete

It is not `.complete`, so a run processes it again, and the daemon counts it as at rest, so switching again renders it too.
`.unprocessed` (what a failed `loadOutliersForMerge` sets) would make the daemon only record the method on the next switch.
