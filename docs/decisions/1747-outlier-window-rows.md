# 1747: outlier window rows test (E6, #1966)

**Decision.** Both clients carry the id `outlier.window.count` on the "Information about N outlier groups" text
(registered in `gherkin/ui/ids.json`). The desktop window title is `outlierWindowTitle(...)`, `ui.outliers_for_frame`
with the frame, as the gui's. The desktop test host draws the outlier window content in its overlay (only for
features using the window-title step), since it cannot see AWT windows. The gui and desktop group lists are aligned
on the same size filter so the pinned counts match.

**Verification.** `uiOutlierWindowRows` on both clients (CI ui shards), `IdRegistryTest`, `IdRegistryTests`,
`StepCoverageTests`, `OutlierWindowTests`, desktop title unit test and `SecondaryWindowsWiringTest`,
`python3 i18n/check.py`. Mutations: gui without the per-frame refill, and the desktop list ignoring the frame, each
fail the feature in their own client. No UI tests were run on this Mac.
