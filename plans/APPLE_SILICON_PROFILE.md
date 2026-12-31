# star on Apple silicon: profile and ranking of the speed work

## Verdicts and ranking

Runs at Full on Apple silicon are not limited by the CPU kernels these candidates are about. Over
200 frames star used 0.7 to 4 of 18 cores, held its GPU pools off for almost the whole run while
waiting for memory, and spent its busy threads reading, decoding and writing TIFFs.

| held ticket | verdict | the number behind it |
|---|---|---|
| 1. Release the CPU slot while waiting for the GPU | **Drop** | Worst case, moving camera at Light: 99.7 s of waiting for a CPU slot, summed over waiters, and a ceiling of 3.4% of the run. Fixed camera at Light: 0.94 s in an 1128 s run. |
| 2. Run AKAZE's CPU steps in parallel | **Do it, at low priority** | 76 s of single-threaded work over 200 moving-camera frames: about 12 s of a 688 s run (1.8%) saved. Nothing on a fixed camera. |
| 3. Port the exact median, warp, coverage and band merge to arm64 | **Drop** | With the default GPU merge these kernels do not run (at most 0.27 s in any GPU arm), cloud-aware merge included. |

Ranking by the saving expected, as a share of run time:

| rank | candidate | expected saving, default settings | most it could save in any arm |
|---|---|---|---|
| 1 | AKAZE CPU steps in parallel (ticket 2) | 1.8% moving, 0% fixed | 3.9% (moving, Light) |
| 2 | Horizon masks decoded 8.9 times each | 1 to 2% moving, 0% fixed | 2% |
| 3 | Keypoint detector tails on the GPU | about 2% moving, 0.4% fixed, if the tails halved | 3.7% (moving, tails free) |
| 4 | Consensus masks written and not read | 0.4% moving, 0% fixed | 2% (moving, Light) |
| 5 | arm64 median and warp kernels (ticket 3) | 0% | 13% of a moving CPU-merge run (ceiling) |
| 6 | Release the CPU slot during GPU waits (ticket 1) | 0% (no GPU slot waits at Full) | 3.4% (moving, Light; ceiling) |
| 7 | Pyramid texture-to-buffer copies | 0.2% | 0.2% |
| 8 | FFT buffers per tile in the cloud velocity search | under 0.1% (cloud-aware only) | under 0.1% |
| 9 | Two planes filled before each GPU merge and never read | under 0.1% | 0.1% |
| 10 | Coverage warps after a GPU star merge, cloud-aware on | 0% | 0.02% |

**Larger than any of these, and not on the list:** image decode and write under memory pressure.
`decode.other` sums to 3200 to 3600 thread-seconds in every arm but Light (15 to 19 ms at best,
1.7 to 2.2 s on average), each frame is decoded 5 to 9 times, and TIFF reading, decoding and writing
are most of the busy samples. This profile does not say how much of the wall time that is, or how
much could be saved: it needs its own measurement.

How the shares are worked out. A timer's seconds are summed over threads that run side by side, so
they are not wall time. "Expected" divides the seconds saved by the number of such operations that
ran at once, measured from the log (moving keypoint ops: 1275 op-seconds in a 258 s phase, 4.9 at
once; fixed: 3.4; moving at Light: 1.5). "Ceiling" assumes the whole of the saved time was on the
critical path. Both are estimates from measured parts, not measured speed-ups.

### Ticket 1: drop

`withGPUSlot` called while holding a CPU slot, seconds summed over the run:

| arm | waiting for the GPU slot | duty-cycle sleep | all waits for a CPU slot | run wall |
|---|---|---|---|---|
| fixed, default | 0.00 | – | 0.01 | 1340 |
| moving, default | 0.00 | – | 5.2 | 688 |
| fixed, Light | 35.2 | 116.2 | 0.94 | 1128 |
| moving, Light | 30.8 | 83.3 | 99.7 | 826 |

The slot is held idle as the ticket says, but little waits for it. Moving at Light is the worst
case: the 114 idle slot-seconds are 3.4% of its 4 slots over the run, and the slots were not full
(mean %cpu 157, so about 1.6 of the 4; mean queue depth at each ask 0.1, at most 5). The 99.7 s of
waiting is summed over concurrent waiters and is not wall time.

### Ticket 2: do it, at low priority

Moving, default, 200 frames: determinant 55.2 s (202 ms at best per frame), extrema 14.3 s,
descriptors 4.8 s, subpixel 1.4 s and orientation 0.8 s, 76 s in all (77 to 80 s in the other Full
arms).
At four times faster these steps give back about 60 op-seconds, 12 s of wall at 4.9 ops at once.
The saving is small; it is worth it because the cores are idle, the change is contained and OpenCV's
own loops show the shape. A fixed-camera sequence runs no AKAZE and gains nothing. At Light the
thread limit will keep the real gain well under the ceiling.

### Ticket 3: drop

GPU-merge arms: `median.cpu` and `warp.cpu` never ran on a moving camera and ran 2 and 16 times
(0.27 s and 0.13 s) on the fixed cloud-aware arm. CPU-merge arms: on moving frames `median.cpu` sums
to 853 s and `warp.cpu` to 755 s, the two are 28% of the busy samples that are not file I/O, and the
merge phase is 478 s against 375 s with the GPU. So the most a port could give a moving CPU merge is
about those 103 s (13% of 799 s), and it would recover only part of it. On the fixed camera the
CPU-merge run was no slower than the GPU one (1178 s against 1340 s). Only someone who turns the
GPU merge off pays this cost on Apple silicon.

### The smaller candidates

- **Coverage warps after a GPU star merge:** 2 calls, 0.18 s (fixed, cloud-aware); none on moving.
- **FFT buffers per tile:** `searchTile` sums to 76 to 92 s (0.5 ms a call), but allocation is 1.5%
  of the samples under `cloudAwareRefine`, themselves 1.6 to 2.4% of all samples.
- **Pyramid copies:** 480 to 496 GB blitted per run at 368 GB/s (min of 30) is 1.35 s of GPU time.
  The CPU `memcpy` after it never ran: on unified memory the Mat already sits over the buffer.
- **Keypoint tails:** moving: SIFT 74 s less 28 s of pyramid, plus 80 s of AKAZE CPU steps (most of them
  ticket 2's); fixed: SIFT 69 s less 35 s.
- **Planes filled and never read:** 0.11 to 0.69 s summed.
- **Horizon masks:** moving: 1780 decodes of 200 masks, 45 ms each on average (35 ms at best), so
  about 71 s of redundant decoding. Fixed: one decode.
- **Consensus masks:** moving: 210 to 325 s summed, 1.0 to 1.6 s a mask (100 to 150 ms at best).
  Merging started 3 s after alignment validation at Full and 17 s after it at Light, the gap in
  which they are written. The fixed sequence writes none.

## What to trust

- **Memory was tight.** 36 GB, and the compressor passed 10 GB in the fixed default, cloud and
  CPU-merge arms and the moving cloud and CPU-merge arms (up to 23 GB). Wall times are not
  comparable between arms: the fixed default run (1340 s) was slower than the same work with
  cloud-aware merge added (1131 s). The ranking rests on the timers and samples.
- **Samples are thread samples, not CPU time.** `sample` sees a thread blocked in `pread` or `write`
  like a running one; waits on locks and queues are left out. The shares under "Samples by symbol"
  set aside the file calls (`pread`, `pwrite`, `read`, `write`, `open`, `close`, `fsync`, `lseek`,
  `rename`, `getattrlist`); `analyze.py` prints both. `_platform_memmove` on the moving sequence is almost all `PackBitsDecode` (those frames are
  compressed; the fixed ones are not).
- The work folder was on a volume mounted at `/Volumes/rp-dev`, whose type was not recorded.
- One run per arm. Timer minima are the min-of-K of each function on real frames.
- The timers take a mutex on each call.

## Method

### Machine

marmot: Mac17,14, Apple M5 Max, 18 cores, 36 GB, macOS 27.0.1, running the GPU median merge (the
owner allowed it on this node). star commit `7b879a1e1294` with
`scripts/profile/instrumentation.patch` (timers only), release cli.

### Input

Frames 401 to 600 by name (not the first 200) of two sequences under `/mammoth/star_validated`:

| sequence | folder | frame size |
|---|---|---|
| fixed camera | `LRT_04_22_2023-a7riiia-1-aurora-topaz` | 7952 × 5304 (42 MP) |
| moving camera | `LRT_09_24_2022-a7iv-2-aurora-topaz` | 7008 × 4672 (33 MP) |

Each arm got a fresh APFS clone of its 200 frames.

### Arms

| arm | what differs from the default |
|---|---|
| `default` | nothing (Full, GPU merge) |
| `cloud` | `--cloud-aware-merge` |
| `cpu-merge` | `STAR_USE_GPU_FOR_MERGE=0` |
| `light` | `--use light` |

The moving sequence also gets `--moving-camera`, and every arm `-l debug`.

### Commands

On an Apple silicon node on which the GPU median merge may run (`mason node use off` on the
coordinator first, `on` afterwards), in a clone of this repository:

```sh
git checkout --detach 7b879a1e1   # the commit measured; leave this line out to profile the current one
for pair in static:LRT_04_22_2023-a7riiia-1-aurora-topaz moving:LRT_09_24_2022-a7iv-2-aurora-topaz; do
    mkdir -p ~/star-profile-input/${pair%%:*}
    ls /mammoth/star_validated/${pair#*:} | grep -iE '\.(tif|tiff|jpg|jpeg|png)$' | LC_ALL=C sort |
        sed -n '401,600p' | while read -r name; do
            cp "/mammoth/star_validated/${pair#*:}/$name" ~/star-profile-input/${pair%%:*}/
        done
done
bash scripts/profile/profile.sh --static ~/star-profile-input/static --moving ~/star-profile-input/moving \
    --gpu-merge-allowed --work ~/star-profile-work --out ~/star-profile-out
```

`--out` must not exist yet. The script builds the instrumented cli in a scratch worktree
(`.build/profile-worktree`), runs the eight arms and writes `summary.md` into the results folder;
`python3 scripts/profile/analyze.py ~/star-profile-out` writes it again. The "Samples by symbol"
shares come from the current `analyze.py`, not the measured commit's: after the run, `git checkout -`
and run that command. Remove the worktree
(`git worktree remove --force .build/profile-worktree`) after changing commit, so that it is rebuilt.
To check the scripts on an Apple silicon machine that must not run the GPU merge, run them on the CPU
alone, on 6 frames of each input folder made above:

```sh
bash .mason/scripts/link-artifacts.sh
mason run --needs compile -- swift build -c release --package-path cli
python3 scripts/profile/profile_run.py --smoke --frames 6 --star "$PWD/cli/.build/release/star" \
    --static ~/star-profile-input/static --moving ~/star-profile-input/moving \
    --work ~/star-profile-smoke-work --out ~/star-profile-smoke-out
```

The raw results of the run reported here (logs, samples, timers, `summary.md` with the full symbol
tables) are in `/mammoth/star_profile/t4555`.

## Raw numbers

### The runs

| measure | fixed default | fixed cloud | fixed cpu-merge | fixed light | moving default | moving cloud | moving cpu-merge | moving light |
|---|---|---|---|---|---|---|---|---|
| exit code | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| wall s | 1340 | 1131 | 1178 | 1128 | 688 | 689 | 799 | 826 |
| user+sys CPU s | 912 | 1028 | 2009 | 867 | 1351 | 1444 | 3152 | 1272 |
| mean %cpu (of 1800) | 67 | 88 | 186 | 76 | 179 | 205 | 377 | 157 |
| mean GPU % | 41 | 44 | 9 | 57 | 51 | 50 | 19 | 65 |
| peak footprint GB | 22.6 | 24.9 | 24.3 | 12.6 | 19.3 | 23.7 | 29.6 | 12.8 |
| compressor GB before | 5.4 | 2.9 | 1.8 | 3.2 | 1.6 | 2.4 | 4.5 | 1.7 |
| compressor GB max | 20.1 | 19.9 | 18.2 | 3.2 | 3.0 | 16.1 | 23.0 | 3.0 |
| memory waits | 394 | 392 | 393 | 397 | 919 | 917 | 917 | 688 |
| waited s, summed | 69208 | 59477 | 61560 | 12272 | 21328 | 20914 | 26478 | 6259 |
| GPU pools off s | 1299 | 1087 | 1135 | 1088 | 645 | 628 | 739 | 686 |
| times pools went off | 90 | 180 | 196 | 200 | 49 | 71 | 62 | 242 |
| texture pool hits | 85 | 258 | 172 | 0 | 12877 | 14078 | 11965 | 21286 |
| texture pool misses | 17115 | 16942 | 17028 | 17200 | 53723 | 52522 | 54635 | 45314 |
| image decodes | 1106 | 1059 | 1237 | 1792 | 1790 | 1788 | 1789 | 1781 |
| decodes per frame | 5.53 | 5.29 | 6.18 | 8.96 | 8.95 | 8.94 | 8.95 | 8.90 |

### Phases

The op types overlap. Fixed-camera runs have no per-frame horizon detection.

| op (first to last log line, s) | fixed default | fixed cloud | fixed cpu-merge | fixed light | moving default | moving cloud | moving cpu-merge | moving light |
|---|---|---|---|---|---|---|---|---|
| HorizonDetectionOp | – | – | – | – | 1–253 | 1–249 | 1–251 | 1–326 |
| HorizonMergeOp | 1–32 | 1–32 | 1–31 | 1–32 | 39–254 | 34–249 | 40–252 | 13–333 |
| KeypointOp | 32–173 | 32–155 | 31–153 | 32–352 | 53–311 | 61–311 | 60–317 | 25–342 |
| HomographyOp | 85–173 | 77–155 | 79–153 | 64–352 | 58–311 | 70–311 | 66–317 | 28–343 |
| AlignmentValidationOp | 173–173 | 155–156 | 153–153 | 352–353 | 311–311 | 311–311 | 317–317 | 343–343 |
| HorizonConsensusOp | – | – | – | – | 314–314 | 314–314 | 321–321 | 360–360 |
| MergeOp | 173–1340 | 156–1131 | 153–1178 | 353–1128 | 314–688 | 314–689 | 321–799 | 360–826 |

### Timers

`–`: never called. The `gpu.cpuslot.*` rows count only callers holding a CPU slot.
`median.gpu_requested` also counts small median calls made while the GPU merge is on.

| timer: total s / calls / min ms | fixed default | fixed cloud | fixed cpu-merge | fixed light | moving default | moving cloud | moving cpu-merge | moving light |
|---|---|---|---|---|---|---|---|---|
| `akaze.total` | – | – | – | – | 101.12 / 200 / 351.845 | 104.93 / 200 / 359.494 | 104.43 / 200 / 359.596 | 101.93 / 200 / 387.626 |
| `akaze.pyramid.gpu` | – | – | – | – | 24.58 / 200 / 63.802 | 24.76 / 200 / 64.719 | 25.82 / 200 / 64.772 | 37.23 / 200 / 98.736 |
| `akaze.determinant` | – | – | – | – | 55.18 / 200 / 201.682 | 58.12 / 200 / 202.039 | 57.06 / 200 / 202.031 | 46.14 / 200 / 193.349 |
| `akaze.extrema` | – | – | – | – | 14.32 / 200 / 50.984 | 14.81 / 200 / 51.181 | 14.50 / 200 / 51.964 | 12.53 / 200 / 50.171 |
| `akaze.subpixel` | – | – | – | – | 1.35 / 200 / 4.882 | 1.39 / 200 / 5.001 | 1.33 / 200 / 5.138 | 1.19 / 200 / 4.619 |
| `akaze.orientation` | – | – | – | – | 0.78 / 200 / 2.863 | 0.79 / 200 / 2.832 | 0.78 / 200 / 2.884 | 0.67 / 200 / 2.798 |
| `akaze.descriptors` | – | – | – | – | 4.77 / 200 / 16.909 | 4.92 / 200 / 17.709 | 4.82 / 200 / 17.434 | 4.11 / 200 / 16.944 |
| `sift.total` | 69.43 / 200 / 260.827 | 70.60 / 200 / 227.884 | 67.33 / 200 / 231.190 | 93.14 / 200 / 426.681 | 73.97 / 200 / 284.488 | 71.17 / 200 / 287.370 | 77.14 / 200 / 288.779 | 86.49 / 200 / 318.320 |
| `sift.pyramid.gpu` | 34.80 / 200 / 105.753 | 31.89 / 200 / 99.177 | 31.44 / 200 / 105.327 | 61.18 / 200 / 287.858 | 27.53 / 200 / 123.965 | 27.56 / 200 / 125.561 | 27.36 / 200 / 123.752 | 47.38 / 200 / 153.190 |
| `gpu.cpuslot.wait_for_gpu_slot` | 0.00 / 2510 / 0.000 | 0.00 / 2510 / 0.000 | 0.00 / 200 / 0.001 | 35.19 / 2510 / 0.000 | 0.00 / 1000 / 0.000 | 0.00 / 1000 / 0.000 | 0.00 / 400 / 0.000 | 30.80 / 1000 / 0.000 |
| `gpu.cpuslot.in_gpu_slot` | 139.52 / 2510 / 4.600 | 133.42 / 2510 / 5.370 | 31.43 / 200 / 105.306 | 116.18 / 2510 / 4.808 | 115.51 / 1000 / 6.933 | 139.85 / 1000 / 8.281 | 43.12 / 400 / 26.328 | 83.30 / 1000 / 7.441 |
| `gpu.cpuslot.duty_sleep` | – | – | – | 116.18 / 2510 / 4.808 | – | – | – | 83.30 / 1000 / 7.441 |
| `cpu.wait_for_cpu_slot` | 0.01 / 2274 / 0.000 | 0.00 / 2273 / 0.000 | 0.00 / 2277 / 0.000 | 0.94 / 2274 / 0.000 | 5.23 / 6003 / 0.000 | 5.42 / 6023 / 0.000 | 14.79 / 6013 / 0.000 | 99.72 / 6003 / 0.000 |
| `median.cpu` | – | 0.27 / 2 / 131.619 | 182.38 / 400 / 44.967 | – | – | – | 853.43 / 600 / 8.348 | – |
| `warp.cpu` | – | 0.13 / 16 / 7.314 | 114.78 / 3160 / 7.570 | – | – | – | 755.27 / 6320 / 6.020 | – |
| `coverage.cpu` | – | 0.13 / 16 / 7.315 | 38.35 / 1580 / 7.570 | – | – | – | 217.96 / 3160 / 6.021 | – |
| `median.gpu_requested` | 71.19 / 2110 / 4.614 | 68.92 / 2110 / 5.391 | – | 146.36 / 2110 / 12.041 | 5.02 / 200 / 6.947 | 5.38 / 200 / 8.293 | – | 15.66 / 200 / 26.415 |
| `earth.band_merge_cpu` | – | – | – | – | – | – | – | – |
| `warp.exact_cpu` | – | – | – | – | – | – | – | – |
| `cloud.coverage_after_gpu_star_merge` | – | 0.18 / 2 / 87.039 | – | – | – | – | – | – |
| `cloud.searchTile` | – | 92.29 / 202496 / 0.000 | – | – | – | 75.98 / 146413 / 0.201 | – | – |
| `cloud.velocity_search_wall` | – | 7.19 / 224 / 10.241 | – | – | – | 20.33 / 200 / 18.023 | – | – |
| `planes.filled_before_gpu_merge` | 0.20 / 200 / 0.461 | 0.14 / 200 / 0.462 | – | 0.11 / 200 / 0.458 | 0.22 / 400 / 0.352 | 0.69 / 400 / 0.353 | – | 0.16 / 400 / 0.354 |
| `planes.filled_before_cpu_merge` | – | – | 0.11 / 200 / 0.459 | – | – | – | 1.33 / 400 / 0.367 | – |
| `decode.horizon_mask` | 0.05 / 1 / 45.699 | 0.04 / 1 / 44.961 | 0.05 / 1 / 48.114 | 0.04 / 1 / 42.513 | 80.57 / 1780 / 36.839 | 84.72 / 1778 / 35.678 | 83.74 / 1779 / 35.305 | 70.16 / 1780 / 34.062 |
| `decode.other` | 3557.73 / 1756 / 15.418 | 3553.18 / 1709 / 15.463 | 3197.32 / 1887 / 15.387 | 438.52 / 2442 / 14.742 | 3591.14 / 1612 / 18.508 | 3417.05 / 1610 / 18.106 | 3386.99 / 1611 / 17.735 | 328.53 / 1603 / 17.014 |
| `consensus_mask.write` | – | – | – | – | 210.04 / 200 / 153.282 | 210.20 / 200 / 148.403 | 270.52 / 200 / 153.292 | 324.96 / 200 / 99.770 |
| pyramid blit, GB (count) | 480 | 480 | 480 | 480 | 496 | 496 | 496 | 496 |

### Samples by symbol

One 2 s `sample` every 15 s, over the whole run.

- **fixed default** (87 sample files): file I/O calls 88% of busy thread samples. Of the rest: `carotene_o4t::sub` 12.0%, `CvtColorLoop_Invoker` 10.0%, `findScaleSpaceExtrema` 8.7%, `cvt64f16u` 8.3%, `mul64f` 7.3%, `distanceTransform` 5.1%, `MorphFilter` 4.2%, `cvt16u64f` 4.2%.
- **fixed cloud** (74 sample files): file I/O calls 85% of busy thread samples. Of the rest: `carotene_o4t::sub` 11.6%, `findScaleSpaceExtrema` 9.3%, `cvt64f16u` 8.6%, `mul64f` 7.5%, `CvtColorLoop_Invoker` 6.2%, `distanceTransform` 4.8%, `MorphFilter` 4.4%, `cvt16u64f` 3.5%.
- **fixed cpu-merge** (77 sample files): file I/O calls 70% of busy thread samples. Of the rest: `medianMergeTyped<unsigned short>` 33.9%, `remapBilinear` 13.6%, `WarpPerspectiveInvoker` 6.4%, `carotene_o4t::sub` 5.9%, `findScaleSpaceExtrema` 4.0%, `remapBilinear` 3.6%, `CvtColorLoop_Invoker` 2.8%, `cv::RemapVec_8u<false>::operator` 2.7%.
- **fixed light** (74 sample files): file I/O calls 47% of busy thread samples. Of the rest: `carotene_o4t::sub` 14.3%, `CvtColorLoop_Invoker` 10.6%, `findScaleSpaceExtrema` 9.0%, `cvt64f16u` 8.0%, `mul64f` 7.1%, `distanceTransform` 5.0%, `MorphFilter` 4.3%, `ResizeArea_Invoker` 3.5%.
- **moving default** (45 sample files): file I/O calls 15% of busy thread samples. Of the rest: `_platform_memmove` 70.2%, `findScaleSpaceExtrema` 2.7%, `carotene_o4t::sub` 1.6%, `gaussSeidelWithData` 1.5%, `Mat::at<float>` 1.5%, `cvt64f16u` 1.4%, `WarpPerspectiveInvoker` 1.2%, `mul64f` 1.1%.
- **moving cloud** (45 sample files): file I/O calls 18% of busy thread samples. Of the rest: `_platform_memmove` 65.3%, `findScaleSpaceExtrema` 2.2%, `gaussSeidelWithData` 1.7%, `horAcc8` 1.4%, `ResizeArea_Invoker` 1.4%, `carotene_o4t::sub` 1.3%, `Mat::at<float>` 1.3%, `cvt64f16u` 1.2%.
- **moving cpu-merge** (51 sample files): file I/O calls 17% of busy thread samples. Of the rest: `_platform_memmove` 44.3%, `medianMergeTyped<unsigned short>` 13.6%, `remapBilinear` 6.4%, `WarpPerspectiveInvoker` 3.3%, `findScaleSpaceExtrema` 1.9%, `medianMergeTyped<unsigned char>` 1.5%, `LZWEncode` 1.5%, `remapBilinear` 1.4%.
- **moving light** (54 sample files): file I/O calls 15% of busy thread samples. Of the rest: `_platform_memmove` 18.0%, `findScaleSpaceExtrema` 10.0%, `carotene_o4t::sub` 6.4%, `Mat::at<float>` 5.6%, `WarpPerspectiveInvoker` 3.3%, `gaussSeidelWithData` 3.3%, `cvt64f16u` 3.1%, `distanceTransform` 2.8%.
