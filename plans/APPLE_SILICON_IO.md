# TIFF decode and write on Apple silicon: cost, repeats and fixes

Task 4864, following plans/APPLE_SILICON_PROFILE.md (task 4555). Measurement only.

## Ranking

On the internal SSD with memory to spare, removing repeated decodes is worth a few percent at most.
The input volume's speed matters far more than anything in the decode path.

| rank | fix | expected wall saving | memory cost | how estimated | confidence |
|---|---|---|---|---|---|
| 1 | Decode each horizon mask once: pin the neighbour masks in `HorizonMergeOp` as originals are pinned | moving: up to 2%; fixed: 0 | about 9 masks (33 MB each, 300 MB) per running op; a 2 GB cache already reaches one decode per mask | 780 of 880 mask decodes are redundant, 31 thread-s of 1589 CPU-s | counts high; wall is a ceiling, not measured |
| 2 | On a slow input volume, read each original ahead, before the op that needs it | USB SSD input: up to the measured penalty, moving 33 to 216 s, fixed 18 to 104 s per 100 frames | free page cache for the frames read ahead (20 to 25 GB per 100 frames, if all at once) | USB arms against internal arms; the drive needs about 47 s to deliver the moving sequence once, which can overlap compute | low: prototyped (task 4888), no saving shown; see "Read-ahead prototype" |
| 3 | In a merge op, share one decode of the frame itself between the star and earth builds (pin it) | under 1% | one frame (200 to 250 MB) per running op | 100 spare decodes per 100 frames, about 4 thread-s | counts high; wall is a ceiling |
| 4 | Keep originals decoded across ops | internal SSD: under 4% (fixed), under 2% (moving); more where reads miss the page cache | 16 GB (moving: 367 decodes) to 32 GB (100 decodes) | replay of each run's accesses through an LRU cache; redundant decodes times 35 ms | high on counts; does not fit a 36 GB Mac |
| 5 | Stop writing consensus masks that the run does not read | about 1% on a moving sequence | none | 17 thread-s, 3.3 GB per 100 frames | a client can show these masks, so this is a product decision |

Not supported by the numbers, so not proposed:

- **Uncompressed input files.** The moving frames are PackBits, which saves nothing on them
  (198 MB against 196 MB). Rewritten uncompressed they ran in 149 and 187 s against 157 and 184 s
  as shipped: no difference outside the spread between repeats.
- **`F_NOCACHE` or `mmap`.** A cold read of a whole frame is 15 to 19 ms on the internal SSD.
- **Changes to the write path.** `fsync` rounds to 0 s in every arm; the output frames take 11 to
  15 thread-s per 100 frames.
- **A wider `IOWork` gate.** Not tested.

## What this can and cannot say

- **Machine.** Apple M5 Ultra, 36 cores, 256 GB, not the M5 Max with 36 GB that task 4555 measured.
- **The memory-bound regime was not reproduced.** The compressor stayed under 0.8 GB in every run
  (task 4555: up to 23 GB). `STAR_MEMORY_LIMIT_MB` narrows star's budget but not the page cache, so
  a re-read here usually comes from RAM.
- **CPU median merge** in every run (`STAR_USE_GPU_FOR_MERGE=0`, `--no-use-gpu`). With the GPU
  merge the merge phase is shorter (task 4555: 375 s against 478 s), so I/O is a larger share there.
- **The machine was busy with other work**, load average 24 to 96. Repeats of one arm differ by up
  to 17% on the internal SSD and 90% on USB.
- **One or two runs per arm.** Treat differences under about 20% as noise.
- A process over 32 GB is killed by MASON here, so there is no arm without a memory limit.

## Method

- Input: frames 401 to 500 by name of task 4555's two sequences. Fixed: 7952 × 5304, uncompressed,
  25.3 GB. Moving: 7008 × 4672, PackBits, 19.8 GB.
- star at `8bb83d53b` with `scripts/profile/io_instrumentation.patch`: every full-image decode (all
  go through `mat_wrapper_load`), every encode and flush, gate and memory waits, op start and end,
  and each CPU work item.
- One run per arm: `scripts/profile/io_profile.py`; analysis: `scripts/profile/io_analyze.py`.
- Arms: `base` has `STAR_MEMORY_LIMIT_MB=28672`; `tight` 18432; `usb` reads its input from a USB SSD
  with temp and output staying internal; `throttle*` caps the input folder's bandwidth, shared by
  all readers and applied to every read, cached or not (a slow volume with no page cache);
  `uncompressed` rewrites the input with `tiffutil -none`. `-r2` is a repeat.
- Raw results (events, logs, monitor, meta): `~/Library/Caches/star-io-4864/results` on the machine
  that ran them. Copying them to `/mammoth/star_profile/t4864` was refused by the session's
  permissions.

```sh
python3 scripts/profile/io_analyze.py ~/Library/Caches/star-io-4864/results
```

To run an arm, apply the patch in a scratch worktree, build the release cli there, then:

```sh
MASON_REMOTE_SHIM=off mason run --needs compile=4 -- python3 scripts/profile/io_profile.py \
    --star <scratch>/cli/.build/release/star --source <frames folder> --sequence moving \
    --arm base --memory-limit-mb 28672 --work <scratch folder> --out <results folder>
```

For the case this report does not cover (36 GB, GPU merge), run the same on marmot with
`--gpu-merge-allowed` and no memory limit. Never pass that flag on a Mac that cannot run the GPU
merge.

## Critical path

Definitions, each as a share of the run's wall time:

- **(a) in flight:** the union of the time during which at least one decode, or encode and flush,
  was running. It overstates the possible saving: other work usually runs beside it.
- **(b) in flight with nothing else:** (a) less any time at which some thread's CPU work item was
  doing something other than I/O or waiting for a stream. It is the closest measure here of time
  that would disappear if I/O were free. It misses GPU work and Swift code outside `NativeWork`,
  and a busy machine stretches the other work, so read it as an estimate, not a bound.
- **(c) merge stretch:** the time in which `MergeOp` is the only kind of op running, and the share
  of it with I/O in flight.

| sequence, run | wall s | (a) decode | (a) write | (a) either | (b) | (c) stretch: in flight / alone |
|---|---|---|---|---|---|---|
| moving, base | 157 | 32% | 19% | 38% | 8% | 23% / 0% |
| moving, base-r2 | 184 | 34% | 23% | 45% | 6% | 36% / 1% |
| moving, tight | 281 | 39% | 13% | 45% | 4% | 28% / 1% |
| fixed, base | 144 | 25% | 8% | 31% | 1% | 39% / 1% |
| fixed, base-r2 | 164 | 25% | 21% | 40% | 1% | 50% / 1% |
| fixed, tight | 171 | 18% | 8% | 24% | 2% | 32% / 2% |

(b), 1 to 8%, is the figure that estimates the possible saving on the internal SSD. All image
decoding together is 103 thread-s (moving) and 47 thread-s (fixed) against 1589 and 1136 CPU-s.
Those decode seconds include the read.

## Input volume speed

`diskutil info`: internal is APFS on Apple Fabric, solid state; `/Volumes/sp` is case-sensitive
APFS on an external USB SSD, solid state. A single cold read of a moving frame takes 15 ms from the
first and 468 ms from the second (about 13 GB/s against 420 MB/s).

| arm | wall s | (a) either | (b) | compressor max GB |
|---|---|---|---|---|
| moving, internal (two runs) | 157, 184 | 38%, 45% | 8%, 6% | 0.7 |
| moving, USB (two runs) | 203, 386 | 62%, 85% | 18%, 41% | 0.6 |
| moving, input capped at 1000 MB/s | 220 | 85% | 4% | 0.6 |
| moving, input capped at 400 MB/s | 403 | 99% | 21% | 0.7 |
| fixed, internal (two runs) | 144, 164 | 31%, 40% | 1%, 1% | 0.8 |
| fixed, USB (two runs) | 172, 258 | 56%, 80% | 18%, 21% | 0.8 |

On USB the time goes into first reads: the median original decode in `HorizonDetectionOp` rises from
270 ms to 3 s and 6 s (moving), and the static horizon's sample in `HorizonMergeOp` from 63 ms to
2.4 s (fixed), with several streams sharing the drive. Under the 400 MB/s cap, which every re-read
also pays, moving takes 2.4 times as long as on the internal SSD: there, repeated decodes of
originals (143 GB read for a 20 GB sequence) are what costs.

## Why frames are decoded repeatedly

Nothing is evicted from `DecodedFrameStore`: an entry lives only while some op pins it. There are
also two loaders that do not share: the store (behind the C++ merges) and `ImageCache` (everything
else), whose entries are weak and go as soon as their user drops the image.

The run's `DecodedFrameStore:` log line counts only the store. In the moving base run it says 3900
loads, 2901 hits, 999 decodes; the events give the same three numbers. **780 of the 999 are horizon
masks**, so task 4555's "8.95 decodes per frame" was mostly masks: confirmed. The line leaves out
another 802 decodes made through `ImageCache`.

Each mask is decoded 8.80 times: once by its own frame through `ImageCache`, and about 7.8 times by
`HorizonMergeOp`'s median merge of neighbour masks, which goes through the store and is never
pinned (`pinNeighborDecodes` pins originals only). The repeats come 0.1 s apart (median).

### Moving, base (100 frames, 1801 decodes)

| class | entry point | op | decodes | files | per file | summed s |
|---|---|---|---|---|---|---|
| horizon | store, unpinned | HorizonMergeOp | 780 | 100 | 7.80 | 31 |
| original | store, pinned | MergeOp | 219 | 100 | 2.19 | 16 |
| original | ImageCache, `FrameAlignmentProcessor:826` (keypoints: sky, then earth) | KeypointOp | 200 | 100 | 2.00 | 7 |
| mergedHorizon | ImageCache, `FrameHorizonProcessor:366` | KeypointOp | 200 | 100 | 2.00 | 8 |
| original | ImageCache, `FrameAlignmentProcessor:1105` (the frame itself: star, then earth) | MergeOp | 200 | 100 | 2.00 | 9 |
| original | ImageCache, `FrameHorizonProcessor:2454` | HorizonDetectionOp | 100 | 100 | 1.00 | 28 |
| horizon | ImageCache, `FrameHorizonProcessor:2432` | HorizonMergeOp | 100 | 100 | 1.00 | 4 |
| original | ImageCache, `ImageSequence:24` | none | 2 | 1 | 2.00 | 0 |

| class | why decoded again | decodes | median s since last use |
|---|---|---|---|
| horizon | never pinned | 732 | 0.1 |
| horizon | the store had it, `ImageCache` did not | 48 | 0.3 |
| mergedHorizon | weak cache entry freed | 100 | 22 |
| original | weak cache entry freed | 287 | 22 |
| original | the other loader had it, the store did not | 156 | 15 |
| original | the other loader had it, the cache did not | 115 | 0.7 |
| original | pin released between ops | 63 | 3 |

### Fixed, base (100 frames, 1308 decodes; log line: 3088 loads, 2131 hits, 957 decodes)

| class | entry point | op | decodes | files | per file | summed s |
|---|---|---|---|---|---|---|
| original | store, pinned | MergeOp | 957 | 100 | 9.57 | 33 |
| original | ImageCache, `FrameAlignmentProcessor:1105` | MergeOp | 200 | 100 | 2.00 | 7 |
| original | ImageCache, `FrameAlignmentProcessor:826` | KeypointOp | 100 | 100 | 1.00 | 4 |
| original | ImageCache, `FrameHorizonProcessor:706` (static horizon's sample) | HorizonMergeOp | 48 | 48 | 1.00 | 3 |
| original | ImageCache, `ImageSequence:24` | none | 2 | 1 | 2.00 | 0 |
| horizon | `HorizonReferenceMaskCache:96` | none | 1 | 1 | 1.00 | 0 |

| class | why decoded again | decodes | median s since last use |
|---|---|---|---|
| original | pin released between ops | 752 | 5 |
| original | the other loader had it, the store did not | 205 | 9 |
| original | weak cache entry freed | 134 | 5 |
| original | the other loader had it, the cache did not | 116 | 2 |

A fixed sequence has one mask, so its repeats are all originals: each merge op pins its neighbours,
releases them, and a later op decodes them again. No store load of an original was unpinned, so the
static merge streaming past the pins is not the cause. A tighter budget makes it worse (1617 decodes
at 18 GB against 1308), since fewer ops run at once to share a pin.

### How much cache would remove them

Full decodes if one LRU cache of decoded images served every load, replaying each base run:

| class | now | 1 GB | 2 GB | 4 GB | 8 GB | 16 GB | 32 GB |
|---|---|---|---|---|---|---|---|
| moving horizon masks | 880 | 132 | 100 | 100 | 100 | 100 | 100 |
| moving originals | 721 | 3200 | 2464 | 1521 | 629 | 367 | 100 |
| fixed originals | 1307 | 3387 | 3309 | 2749 | 1980 | 980 | 100 |

A small shared cache for originals would be far worse than the pins star has now. These are replays,
with the same order of loads; a real cache would change the order.

## Read cost against decompression cost

`python3 scripts/profile/decode_bench.py opencv <scratch> <moving frame> <fixed frame>`: one
process, minimum of 5, a real frame of each sequence, in ms. Cold reads use `F_NOCACHE` on a copy
written without caching.

Internal SSD:

| frame | stored as | MB | cold read | warm read | decode from memory | warm imread | direct (read+swap) |
|---|---|---|---|---|---|---|---|
| moving | uncompressed | 196 | 15 | 13 | 9 | 26 | 18 |
| moving | PackBits | 198 | 15 | 15 | 17 | 28 | - |
| moving | LZW | 145 | 11 | 10 | 630 | 587 | - |
| fixed | uncompressed | 253 | 19 | 15 | 12 | 29 | 20 |
| fixed | PackBits | 255 | 20 | 17 | 21 | 33 | - |
| fixed | LZW | 312 | 26 | 23 | 835 | 797 | - |

USB SSD:

| frame | stored as | MB | cold read | warm read | decode from memory | warm imread | direct (read+swap) |
|---|---|---|---|---|---|---|---|
| moving | uncompressed | 196 | 468 | 13 | 8 | 19 | 19 |
| moving | PackBits | 198 | 481 | 15 | 13 | 28 | - |
| moving | LZW | 145 | 356 | 10 | 604 | 652 | - |
| fixed | uncompressed | 253 | 614 | 17 | 10 | 23 | 21 |
| fixed | PackBits | 255 | 599 | 18 | 35 | 46 | - |
| fixed | LZW | 312 | 748 | 20 | 815 | 719 | - |

- Uncompressed and PackBits: a cold read on USB is 20 to 50 times the decode. On the internal SSD
  read and decode are about equal, both tens of ms.
- LZW on 16-bit frames costs 0.6 to 0.8 s to decompress, and on the 42 MP frame makes the file
  bigger. star's writer already leaves such frames uncompressed (`lzwWorthIt`); an LZW *input* would
  be expensive.
- Decompression of 8-bit masks was not benchmarked. In the runs a mask decode took about 40 ms.

## Writes (moving, base)

| written | compression | count | summed s | GB of pixels |
|---|---|---|---|---|
| consensus masks | OpenCV default | 100 | 17 | 3.3 |
| horizon masks | OpenCV default | 100 | 14 | 3.3 |
| merged horizon masks | OpenCV default | 100 | 12 | 3.3 |
| auto-processed (the output frame) | none | 100 | 11 | 19.6 |

## Read-ahead prototype (rank 2, task 4888)

`STAR_READ_AHEAD_MB=N` (unset: off) makes `OriginalReadAhead` read the originals of the frames the
graph has work for, in frame order, into the page cache. It holds at most N MB read and not yet
asked for, and no more than half the memory free above `MemoryMonitor`'s system floor less the
reservations not yet resident. Each read takes one of the volume's `IOWork` streams, and a file
the run has already asked for is skipped.

**Result: no saving shown.** Input on the USB SSD (APFS clone per arm), temp and output internal,
`usb` off against `usb-ra` with N = 4096, frames 401 to 500, `--memory-limit-mb 28672`, CPU median
merge, two runs each, interleaved. The same Mac as above, with the instrumentation patch applied.

| sequence, arm | wall s | (a) either | (b) | original decode median | read-ahead log line |
|---|---|---|---|---|---|
| moving, usb | 239, 185 | 72%, 57% | 19%, 21% | `HorizonDetectionOp` 2.1, 3.1 s | - |
| moving, usb-ra | 284, 191 | 82%, 57% | 19%, 21% | `HorizonDetectionOp` 2.1, 3.1 s | 2 files read, 92 and 91 asked for first |
| fixed, usb | 232, 183 | 78%, 60% | 29%, 18% | sky `KeypointOp` 824, 826 ms; horizon sample 2.4 s | - |
| fixed, usb-ra | 189, 184 | 58%, 53% | 24%, 20% | sky `KeypointOp` 25, 25 ms; horizon sample 2.4 s | 41 and 36 files (9.6, 8.5 GB) read, 59 and 64 asked for first |

Compressor max was 1.5 GB in every run, so reads were not memory bound.

- **The reader loses the race.** The first ops ask for their originals nearly at once: in a moving
  run they had asked for 91 or 92 of the 100 files before the reader reached them. It waits in the
  same first-come gate as those reads, and got 2 files in 50 s. The files it skips are read as
  before.
- **It does work where demand arrives later.** On the fixed sequence the reader got ahead of the
  keypoint ops, whose median decode fell from 0.8 s to 25 ms. The wall time did not clearly
  follow: 232 to 189 s in the first pair, 183 to 184 s in the second. The mean difference, 10%, is
  within the noise of this machine (the two identical fixed `usb` runs differ by 27%).
- **Noise.** Other work was running (load average 53 to 103).
- **Not tested:** a memory-bound Mac, where pages could be dropped before use; a reader that does
  not queue behind the demand reads, or starts before the graph is built; other window sizes.

Results: `~/Library/Caches/star-io-4888/results`. To repeat, add `--read-ahead-mb 4096` to
`io_profile.py`.
