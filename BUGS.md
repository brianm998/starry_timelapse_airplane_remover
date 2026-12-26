# Known bugs

A short list of real, reproduced problems that are not fixed yet, written so an agent who has never seen the
conversation can pick one up.

## How to use this file

* **Add** a bug: copy the template at the bottom, give it the next `BUG-nnn` number (numbers are never reused),
  and fill in every heading. Say what is **measured** and what is only **suspected**; keep them apart.
* **Delete** a bug when it is fixed: remove its whole section, in the same commit as the fix. Git history keeps it.
  If a bug is referenced from a baseline (see "Referenced from"), remove that reference in the same commit. The
  verifier will fail the run until you do, which is deliberate.
* Do not use this file for ideas or wishes. Only things that were reproduced.

---

## BUG-004: per-object removal verdicts differ between platforms and runs while the totals stay put

Found 2026-10-15 comparing the macos-15 (GPU) and ubuntu-24.04 (CPU) CI runs on the full-frame `a7sii_10` JPEG set.

### What was observed

Same 226 measurable labelled objects, same source. Counting an object removed when its median stretch ratio is below 0.5:
* `automatic:false`: 226 removed on both, no object differs.
* `automatic:true`: 188 (macos) vs 189 (linux) removed, **7 individual objects differ** (`00084-12`, `00085-15`, `00086-14`,
  `00088-12`, `00092-6`, `00094-7`, `00096-5`).
* `selective`: 47 removed on both, **2 objects differ** (`00084-12`, `00092-6`).

### Measured 2026-10-26: not run-to-run, and not GPU versus CPU

On the iMac Pro (Vega GPU), `a7sii_10` JPEG, `-c automatic:true`, three runs: **two GPU runs are byte-identical on all 19 output frames**; a **CPU-only run
(`--no-use-gpu --no-use-gpu-for-sift --no-use-gpu-for-akaze`) agrees with the GPU run on every one of the 226 objects (0 verdict differences, largest median-ratio difference 0.004)**.
So the 7 objects that differ between hosted macos-15 and ubuntu-24.04 come from the platforms: different CPU architecture (arm64 against x86-64), different OpenCV builds and SIMD paths, floating-point
differences in alignment and in the decision-tree features. Within one platform the result is stable (that is what the pins rely on).

### Measured 2026-10-26: the differences are whole-group flips, not small numeric drift

Develop run 40400376618, `autoPreservationKeepsAirplanesOutJpeg` (`automatic:true`), macos-15 against ubuntu-24.04, per-object median stretch ratio over the 234 objects both runs could measure:
median absolute difference 0.006, 229 objects within 0.08, and **5 objects that differ by 0.8 to 1.03**: `00095-5` (mac 1.03 / linux 0.00), `00091-5` (mac 0.00 / linux 1.03), `00091-4` (1.02 / 0.01), `00088-12` (0.98 / -0.02),
`00093-6` (1.02 / 0.22). Each flips between "removed" and "left in", in both directions (not one platform always removing more). So what differs is a group's keep/remove decision (a classifier score near its threshold, or a group split or merged
differently by the blob stage), not the pixel arithmetic after that decision. The artifacts hold only the verifier reports, not `OutlierGroupPaintData.json`, so the scores themselves are still unseen.

### What it means (hypotheses, not yet separated)

Cross-platform floating-point sensitivity in the keypoint/alignment stage or in the classifier's features; a borderline classifier score near the decision threshold for those 7 objects flips with a tiny numeric difference.
To separate: dump the classifier scores of the 7 objects on both platforms (`-w --keep-temp-files`, then `star-removal-verify --temp`, which prints the scores) and see how close to 0 they are.

### How to reproduce

Run the measurement workflow (`.github/workflows/removal-measure.yml`) and compare the `report.json` objects between the two artifacts; or run the same
`a7sii_10` configuration twice on one machine and diff.

### Where to look

`OutlierGroupPaintData.json` under `-w --keep-temp-files` on each platform for one of the objects above; `FrameAirplaneRemover.swift` classification path.

### Referenced from

* `gherkin/removal-thresholds.json` `removed_fraction_min`.

### Status

Open, low priority: the pins and the aggregate check already tolerate it. Narrowed to a cross-platform numeric difference; next step is comparing the 7 objects' classifier scores on macOS and Linux CI.

---

## BUG-005: `star -c selective` crashed with SIGSEGV on a hosted macos-15 runner while merging horizons (intermittent)

Found 2026-10-16 in the first CI run of the removal features on PR 14 (Gherkin run 38832664368, job `cli (macos-15)`).

### What was observed

`testSelectiveRemovesOnlyTrailsFeature` (selective on `a7sii_10_16bit`, release cli, no other flags except `-l info -c selective`) failed with
`star exited 11` after 47 s. The log ends with:

```
FrameHorizonProcessor.swift@268: frame 0 making merged horizon
FrameAirplaneRemover.swift@101: frame 0 transitioning to state mergingHorizon
FrameHorizonProcessor.swift@352: frame 0 making merged horizon 19 neighboringHorizons
FrameHorizonProcessor.swift@470: frame 0 saved median horizon as global reference .../star_temp_a7sii_10_16bit/mergedHorizon...
*** star has crashed ***
signal: SIGSEGV (invalid memory access)
```
All 19 frames had reached `horizonDetected` first. The other four features in the same job (same binary, same runner, `automatic:false` on a7sii_10,
`automatic:true` on a7sii_10 and a7sii_10_16bit, the plain open-and-process) passed, and this same selective configuration on this dataset ran
cleanly in three other runs on macos-15 (measurement run 38823906748: selective, selective repeat, selective CPU-forced) and on ubuntu-24.04 and
locally. So it is not deterministic.

### Measured

2026-10-26: **not reproduced locally in 12 of 12 runs** (iMac Pro, release cli built that morning, `-l info -c selective` on a 16-bit TIFF copy of the 19 `test_a7sii_10` frames made with
`magick -depth 16 -compress lzw`, a fresh copy each run, each run left going for 25 s past the "saved median horizon as global reference" line or until it exited; none crashed). That leaves the memory-pressure and
paravirtual-GPU hypotheses (a 7 GB / 3-core VM) as the live ones, and a hosted-runner-only race that a 36-thread machine does not hit. Only the log above. No crash report or `star_temp` directory was captured (the runner deletes it). Hosted macos-15 VMs have little RAM
(see the memory-gate comments in `.github/workflows/gherkin.yml` for the desktop leg) and expose a paravirtual GPU.

2026-11-04: the same SIGSEGV signature (no stack) appeared on ubuntu-24.04 in nightly Gherkin run 41789260064: after 'saved median horizon as global reference' (08:48:28) and, in `uiStartDuringRun`, right after a stopped run's frame wrote its outliers (08:49:47, 08:55:39), each after 'all operations cancelled'. The Linux crash handler now also writes a glibc `backtrace_symbols_fd` of the crashing thread to stderr and star's log, so the next occurrence names the site; record it here.

2026-11-04, later: the new backtrace named the site for the Linux `uiStartDuringRun` crash (PR run 41814682342): `AsyncOperation.finish()` -> the `state` setter -> a call into statically linked Foundation, a second after `FrameGraphBuilder: all operations cancelled`, while the stopped run's operations were draining. swift-corelibs-foundation (Linux, Windows) keeps each operation's dependents as unretained pointers and walks them when it finishes; a stop makes the queued dependents run, finish and be freed while the operation they depend on still runs, so its finish touches a freed object. Darwin's Foundation does not do this, which fits macOS never crashing. `CancelledOperationKeeper` now holds every cancelled operation until what it depends on has finished. This explains the stop/supersede crash only: the first sighting above (no stop, after the merged horizon is saved, macos-15) is not a stop, so it stays open.

2026-11-09: the macOS crash handler now also writes the crashing thread's backtrace (`backtrace_symbols_fd`) to stderr and star's log, as the Linux one does, because a hosted macos-15 runner keeps no crash report. The next occurrence of the first sighting will name its site; `CrashHandlerBacktraceTests` pins it. The bug itself is still open.

### What it means (hypotheses, not yet separated)

A race or use-after-free in the merged-horizon step (several frames' horizon tasks run concurrently); a memory-pressure failure on the 7 GB VM
(SIGSEGV from an unchecked allocation); or the paravirtual-GPU path. Nothing here distinguishes them.

### How to reproduce

Re-run the `cli (macos-15)` job of the Gherkin workflow a few times and see whether it recurs. Locally: `star -l info -c selective <fresh copy of a7sii_10_16bit> <out>` in
a loop; set the diagnostic log (`-f debug`) so the crash details are kept (the message says they are reported on the next run).

### Where to look

`StarCore/Sources/StarCore/FrameHorizonProcessor.swift` lines ~268 to ~470 (merged horizon and the global reference), `RunMarker.swift` (crash markers).

### Referenced from

None. It makes `selectiveRemovesOnlyTrails` flaky on macos-15 until understood.

### Status

Open. Seen once in three macos-15 runs of that feature (run 38832664368 failed; the same job passed in 38838922701 and 40259054830); not reproduced locally.

---

## BUG-006: desktop Gherkin legs "hang": the evidence points at the client's render loop, not stard

Found 2026-12-11 while reading the nightly desktop shard logs of 11-25 to 12-10 for task #2469.

### What was observed
`gherkin.yml` and `gherkin/README.md` blamed "stard wedges after frame 0's alignment" (about 3 runs in 14). The dumps read for this
ticket show stard idle or working normally while the test JVM's event thread is in Skia `_nDrawPicture`.

### Measured
| Run (job id) | Shard | Feature | Class | Deciding stack line |
|---|---|---|---|---|
| 143211959526 (linux, 2026-12-02) | desktop-linux 2 | autoHorizonVideo | client render | stard pid 5636 at 0% CPU, log ends at `stard: ready`; `AWT-EventQueue-0` 368 s CPU, RUNNABLE in `org.jetbrains.skia.CanvasKt._nDrawPicture` under `RenderNodeLayer.drawLayer` |
| 145741973355 (windows, 2026-12-05) | desktop-windows 3 | autoMovingTiff16 | client render | stard aligned and wrote frames 2-5, then the test JVM printed `RENDER WEDGE: When I process every frame` |
| 12-05 ui shards (linux, windows, macos) | ui | uiGalleryLocation, uiGalleryVideoImport, uiOpenWhileProcessing, uiPainterWaitsForExtraction, uiVideoImportCancel | client render | `RENDER WEDGE` |

Numbers above are as reported in the ticket; I could not fetch CI logs in this step. The 12-02 run's relation to the #1563 fixes
(59993e265, c86bba8fb, both committed 2026-12-02 05:28-05:40 PST) is not established. No dump of these 12 nights shows a stard
signature (threads parked in `DecodedFrameStore.load` / `FrameSource.waitUntilAvailableBlocking`, or blocked in `write` on fd 2).
The October-November #53/#54 dumps were NOT re-read: hypothesis (b) is not ruled out for them.

### What it means (hypotheses, not yet separated)
Suspected, from code: the processing modal's gear (`rememberGearAngle`, an infinite transition) ran whenever the modal was composed,
including in a hidden or minimized window, and only `@ui` features set `LocalReduceMotion`. The Compose clock then never idles and a
software renderer draws the modal back to back. A silent `stard.log` just means the client stopped asking. Fix made: the gear stands
still while `LocalWindowShowing` is false, and while shown it is stepped by a 100 ms tick (`GEAR_TICK_MS`) instead of an infinite
transition, so the frame clock has no work between ticks. Not shown: that this removes the CI wedge.

### How to reproduce
`ProcessingArtTest.hiddenWindowKeepsGearStillAndClockIdle` and `shownGearStepsOnATickNotOnEveryFrame` (the mechanism, not the timing).

### Where to look
`ProcessingModal.kt` (`rememberGearAngle`, `Flipbook`), `DesktopFeatureRunner.kt` (`StepWatchdog`), `gherkin/hang-watchdog.sh`.

### Referenced from
`.github/workflows/gherkin.yml` (desktop-linux comment), `gherkin/README.md` (stard hang watchdog).

### Status
In progress: the gear's per-frame redraw is fixed; whether that ends the CI wedge is unproven.
Task #4038 also stills the indeterminate spinners and bars and the painter's marching ants (`ui/components/Spinners.kt`) when the
window is hidden, motion is reduced, or the processing window covers them. That too is not shown to remove the wedge.

---

## Template

```markdown
## BUG-nnn: <one line: what is wrong, where>

Found <date> while <doing what>.

### What was observed
<the symptom, with the exact dataset / command / frame>

### Measured
<numbers, with units and coordinate frame. Only things you actually measured.>

### What it means (hypotheses, not yet separated)
<what you think is going on, and what you have not ruled out>

### How to reproduce
<commands a fresh agent can copy>

### Where to look
<files, functions, logs>

### Referenced from
<baseline entries, tests or docs that mention this bug, so they can be removed with it>

### Status
<Open / in progress / owner>
```
