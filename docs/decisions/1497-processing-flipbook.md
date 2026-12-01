# 1497: a flipbook of finished frames in the processing dialog

Task #1506 (spike). **Decision: go.** The dialog's 96 x 64 thumbnail loops the longest run of finished
frames, in the gui and the desktop client.

## The rule

Ship if, in both clients, decoding one processed preview JPEG down to thumbnail size (fits 192 x 128)
takes at most 25 ms (best of 20, one process). At no more than 4 decodes a second that is at most 10% of
one core while the loop fills, under 1% of this 18-core Mac.

## Measurements (2026-12-01)

- Input: `test_data/test_a7sii_10/LRT_00088.jpg`, a real 4240 x 2832 frame, resized to the 1617 x 1080
  preview size with `sips`, JPEG quality 80, 554 KB.
- Machine: iMac Pro, Xeon W-2191B 2.3 GHz, shared with other builds (load average 3 to 25 around the runs).
- Method: one process, warm-up runs, then 20 timed decodes; best and median. The Swift program was
  built with `swiftc -O`; the JVM one called Skiko 0.8.18 (Compose 1.7.3) and `javax.imageio` on JDK 20.
  The Swift time includes opening the file; the Skia times include reading it. Throwaway programs, not
  committed.

| client | decoder | output | best | median |
|---|---|---|---|---|
| Swift | **`CGImageSourceCreateThumbnailAtIndex`, max 192** | 192 x 130 | **8.95 ms** | 9.13 ms |
| Swift | the same, max size fitted to 192 x 128 | 191 x 129 | 8.98 ms | 9.15 ms |
| Swift | full decode (what `FrameImageLoader` does) | 1617 x 1080 | 38.82 ms | 39.86 ms |
| Kotlin | **Skia `Codec` scaled decode 1/8, then linear** | 191 x 128 | **10.93 ms** | 11.19 ms |
| Kotlin | Skia `Codec` 2/8, then linear | 191 x 128 | 14.29 ms | 14.56 ms |
| Kotlin | Skia `Codec` 4/8, then linear | 191 x 128 | 18.87 ms | 19.23 ms |
| Kotlin | Skia full decode, drawn linear + mipmap | 191 x 128 | 30.07 ms | 30.47 ms |
| Kotlin | ImageIO subsampling 4, then area average | 191 x 128 | 43.85 ms | 44.07 ms |
| Kotlin | ImageIO subsampling 2, then area average | 191 x 128 | 61.87 ms | 71.05 ms |
| Kotlin | ImageIO full, then area average | 191 x 128 | 127.72 ms | 128.35 ms |

A full Skia decode drawn small and ImageIO subsampling, the first two ways considered for the desktop,
miss the 25 ms rule. Skia's `Codec` can ask libjpeg to decode at an eighth of the size, which passes.
That averages each block of pixels and skips none, so it does not make stars flicker the way plain
subsampling would. The desktop takes the smallest eighth that still covers the output (1/8 for a
1617 x 1080 preview); anything that is not a JPEG is decoded in full.

## What shipped

- Segment: the longest run of consecutive complete frames, from any start, the earliest on a tie, its
  last **120** frames.
- Loading: one picture at a time, at least **250 ms** apart, on a low-priority task (gui) or a single
  minimum-priority thread (desktop). A picture that fails is retried after 2 s, 5 tries at most. The
  full-size image caches are not used.
- Playback: **12 fps** over the loaded pictures in frame order, once two are loaded. It redraws one held
  small bitmap in a window whose robot is already animating; that cost was not measured separately.
- Memory: at most 120 pictures of about 192 x 130 x 4 bytes, **12 MB**.
- Loading and playback stop when the dialog is dismissed and when its window is minimized or hidden (the
  gui also when the window is entirely covered).
- A click on the thumbnail switches between the loop and the newest frame. On by default, kept for as
  long as the sequence is open.

At 4 loads a second the decode costs about 36 ms (gui) or 44 ms (desktop) of one core per second while
the loop fills, and nothing once it has. Filling 120 frames takes about 30 s.
