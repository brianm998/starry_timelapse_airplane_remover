# Delete the legacy horizon detector

No client could select it, so it is removed with its `config.json` settings. Old configs still load; the keys are ignored.

Stored artifact records keep their masks: the removed inputs are retired keys, and a record made by the legacy
detector (`useCombinedHorizonDetection: false`) is not stale for lacking the combined detector's version. Such a
sequence keeps its legacy masks until something else rebuilds them; a hand-edited config then gets the combined detector.
