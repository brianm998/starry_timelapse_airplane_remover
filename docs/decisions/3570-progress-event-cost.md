# 3570: The desktop client's per-progress-event work is left as it is

## Context

A code audit (item S07 / K12) said the desktop client's work per progress event grows with the number of frames: the state
map is copied and filtered, lists look to be rebuilt as `(0 until n).toList()`, and counts are redone without `remember`.
None of it had been timed. The threshold to act: 2 ms or more per event, or a visible list rebuilt on every event.

## Numbers, 3,000 frames

Time for one frame-state event (median / p95, milliseconds), 2,950 frames complete (most of them, so the sort in
`longestCompleteRun` is near its largest):

| Part | median | p95 |
|---|---|---|
| `ProcessingRepository.fold`: map copy and `StateFlow` equality | 0.042 | 0.055 |
| `SequenceViewModel` collector: filter and one data-version bump | 0.052 | 0.066 |
| `FrameStateCounts`, per consumer | 0.027 | 0.029 |
| `newestComplete` (processing screen) | 0.037 | 0.044 |
| `longestCompleteRun` (processing screen) | 0.044 | 0.056 |
| `ProcessingStatus`'s `values.count` | 0.006 | 0.007 |
| **Sum, one event with every consumer** (four `FrameStateCounts`) | **0.31** | **0.40** |

An earlier run of the same timings gave a sum of 0.39 median, 0.69 p95.

The sum is timed as one block, not added from the rows. It is an upper bound for this work: it has every consumer on screen
at once, and Compose coalesces recompositions to one per drawn frame, so a burst of events recounts less than once each.
It does not include Compose's own recomposition, layout and drawing.

## Recompositions, 20 state events each (measured)

| View | event on | body | list content block | cells |
|---|---|---|---|---|
| Filmstrip | a frame on screen | 0 | 0 | 20 |
| Filmstrip | frame 2000, off screen | 0 | 0 | 0 |
| Grid | a frame on screen | 0 | 0 | 20 |
| Grid | frame 2000, off screen | 0 | 0 | 0 |

So an event recomposes only the cell it is about. The `(0 until n).toList()` in `Filmstrip.kt` and `GridView.kt` is built
when the list's content block runs, which a state event does not cause.

Derived from the code, not measured: the status tray (`StatusTray.kt`) and the processing screen (`ProcessingModal.kt`)
read `frameStates` in their bodies, so each recomposes once for a delivered change, with the recounts above.
`LeftPanel.kt` and `BottomControls.kt` already `remember` their counts, keyed on the states, which change with each
frame-state event that changes a state.

## How it was measured

2026-12-23, on the node `marmot` (the JVM reported macOS, x86_64, 18 CPUs, Java 21.0.4). A temporary JUnit class, not
committed: a `SequenceViewModel` of 3,000 frames with every state and data version filled; each part run 500 times to warm
up, then 1,001 timed with `System.nanoTime`. The collector's body was copied into the test. Recompositions came from
temporary counters in `Filmstrip` and `GridView`, rendered offscreen with `runComposeUiTest`.

## Decision

Change nothing. One event costs well under 2 ms (about a sixth of it) and no visible list is rebuilt. The map is not
throttled, so there is no last-state delivery to guarantee.

Measure again if an event's work comes to 2 ms or more, if a state event starts to re-run a list's content block, or if
sequences grow far past 3,000 frames (the timed work grows at least linearly with the frame count).
