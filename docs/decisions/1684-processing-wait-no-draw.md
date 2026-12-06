# 1684: the processing wait draws nothing (#1729)

**Cause.** In run 47540957497 only `selectiveHorizonTiff16` of windows-2022 Gherkin/desktop shard 1 failed (the other three passed). During
"When I process every frame" the AWT event thread sat in Skia `_nDrawPicture` for 120 s (driven by `waitUntil` -> `fetchSemanticsNodes` ->
`waitForIdle` -> `advanceTimeByFrame`) and the RENDER WEDGE watchdog halted the JVM. The dump said plainArt=true plainPictures=true, so
#1607 and #1631 had not removed the draw, and the stack does not name the picture.

**Decision.** `processEveryFrame` waits in `waitForProcessing`: `mainClock.autoAdvance=false` (restored in a `finally`), a 250 ms real-time
sleep loop, and no render. The state line `<complete>/<total>/<running|idle>` is built from the view model (`processingState`) instead of read
from the `processing.progress` semantics node. Error, engineDown, ProgressStall and the 50-minute deadline are unchanged. Test harness only;
the RENDER WEDGE watchdog stays as the backstop for other steps. Not analysed: the `ui` job on the same run.

**Verification (CI only).** The next windows-2022 Gherkin/desktop shard 1 prints no RENDER WEDGE during "process every frame" and passes all four
features. If it still wedges, suspect the draws in the other steps.
