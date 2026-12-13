# 2345: the processed copy keeps mtimes; config writes retry sharing violations

Earlier fixes (#1741, #2124, #2185, #2293) tuned drawing and holds. The real cause:
`ArtifactInputs.staleStages` compares input-frame size+mtime with the stored record, and the
runner's `copyRecursively` reset mtimes, so every open rebuilt all stages (long on a 2-core
runner, and it erased frame decisions). `copyKeepingTimes` preserves them.
Twelve other failures were `Config.writeJson` hitting a Windows sharing violation on its atomic
replace; it now retries briefly (bounded) and rethrows the original error otherwise.
