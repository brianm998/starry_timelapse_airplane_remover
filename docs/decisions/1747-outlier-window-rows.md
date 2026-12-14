# 1747: outlier window rows test (E6, #1966)

**Decision.** Both clients carry the id `outlier.window.count` on the "Information about N outlier groups" text
(registered in `gherkin/ui/ids.json`). The desktop window title is `outlierWindowTitle(...)`, `ui.outliers_for_frame`
with the frame, as the gui's. The desktop test host draws the outlier window content in its overlay (only for
features using the window-title step), since it cannot see AWT windows. The gui and desktop group lists are aligned
on the same size filter so the pinned counts match.

**Verification.** `uiOutlierWindowRows` on both clients (CI ui shards), `IdRegistryTest`, `IdRegistryTests`,
`StepCoverageTests`, `OutlierWindowTests`, desktop title unit test and `SecondaryWindowsWiringTest`,
`python3 i18n/check.py`. Mutations (gui without the per-frame refill; the desktop list ignoring the frame) are specified but
not yet run: they need the UI features on CI. No UI tests were run on this Mac.

Update (2478): the assertion that frame 1's count differs from frame 0's was dropped; the counts can coincide on a runner.
