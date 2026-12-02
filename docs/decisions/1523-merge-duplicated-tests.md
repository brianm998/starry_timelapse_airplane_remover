# 1523 — merge duplicated tests

Every assertion removed exists elsewhere:

- `testThePassingConditionsAreTheMachineStateOnes` is identical in `AbandonedRunReportsTests` (which also lists `.gpuMergeTurnedOff`); the field-7 bytes are in `testTheWarningCarriesTheRestartPathAndWhetherItPasses`.
- `testTheColumnsShownAtFirstAreTheVectorsDefaults`: `OutlierWindowViewModel.init` sets every `show*` flag from `columns` via `isDefault`; `testTheColumnKeysAreTheVectors` pins `columns` to the vector and `testColumnChoicesAreRemembered` pins a fresh model's `shownColumnKeys` (read from those flags) to the vector defaults.
- The JSON spelling and config.json round trip of `.dirty`: `DirtyCleanMethodTests.testLegacyDirtyMethodsDecodeAsDirty` and `ConfigRoundTripTests`.

Test floors in `.mason/mason.toml` are lowered only to the measured count.
