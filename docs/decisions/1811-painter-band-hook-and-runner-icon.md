# 1811 — painter band test hook, and the runner icon strip

## Problem
`testUiPainterOpensFeature` (Gherkin mac gui, macos-15) failed at `When I paint a band across "painter.canvas"`: the drag,
slow drag and row of clicks all left Reset disabled, and the failure said nothing about why. The other 66 UI tests pass.

The first fix then went red in MASON's `test-gui` on a GitHub runner (run 47982049030) before compiling any test:
`CompileAssetCatalogVariant` for target Star died with `IBPlatformToolFailureException ... AssetCatalogAgent-AssetRuntime`
while compiling `gui/star/StarIcon.icon`. That is the hosted-runner actool/ibtoold crash of decisions 0651/0652. The Gherkin
jobs work around it with `scripts/ci/strip-app-icon.sh`; `.mason/scripts/gui-prepare.sh`, which `test-gui` and `build-gui`
share, did not.

## Decision
1. A probe-only `painter.testpaint` button (only under `-StarUITestProbes`) paints the band through the gesture's own
   `addStroke`/`endSegment` path. `paintBand` clicks it only after the three real gestures fail, and its error now includes
   the app trace; the gesture writes drag-start/drag-end trace notes so the dropped-event cause can be found later.
2. `gui-prepare.sh` runs `strip-app-icon.sh` when `GITHUB_ACTIONS=true`, `RUNNER_ENVIRONMENT=github-hosted`, or the user
   is `runner`. A runner's checkout is thrown away; this Mac and the nodes keep the icon. No starTests test reads the icon.

## Not done
The root cause of the dropped canvas drags on the runner is not fixed; the new traces are there to find it.
