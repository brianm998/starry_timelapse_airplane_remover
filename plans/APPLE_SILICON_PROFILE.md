# star on Apple silicon: profile and ranking of the speed work

**Status: the run on an Apple silicon node is still to be done. There are no results, ranking or verdicts yet.**

## Method

### Machine

An Apple silicon node on which the GPU median merge may run, with MASON sending it nothing else
(`mason node use off` on the coordinator). The script records model, chip, cores, memory, macOS version,
frame sizes and star commit in `machine.json`.

### Input

One fixed-camera and one moving-camera sequence of 24 MP or larger. The first 200 frames (by name) of
each are copied to a local scratch folder, and every arm gets a fresh APFS clone of them.

### Arms

| arm | what differs from the default |
|---|---|
| `default` | nothing (Full, GPU merge) |
| `cloud` | `--cloud-aware-merge` |
| `cpu-merge` | `STAR_USE_GPU_FOR_MERGE=0` |
| `light` | `--use light` |

The moving sequence also gets `--moving-camera`.

### Commands

On the node, in a clone of this repository:

```sh
scripts/profile/profile.sh --gpu-merge-allowed --work ~/star-profile-work --out ~/star-profile-out
```

The script asks for the two sequence folders after the build (`--static` and `--moving` give them
without asking). `--work` and `--out` are a local scratch folder and a new results folder. The script builds the release
cli in a scratch worktree (`.build/profile-worktree`) with `scripts/profile/instrumentation.patch`, runs
the eight arms and writes `summary.md` into the results folder. `scripts/profile/analyze.py <results>`
writes it again from the raw files. Remove `.build/profile-worktree` (`git worktree remove --force`)
after star changes, so that it is rebuilt.

To check the scripts on a machine that must not run the GPU merge, call `scripts/profile/profile_run.py`
with `--smoke --frames 6 --star <built cli>` and any small sequences.

### What is recorded

- Wall and CPU time, peak footprint: `/usr/bin/time -l`.
- Every 2 s: `%cpu`, footprint, compressor size, GPU utilisation (`ioreg`).
- From the debug log: first and last line of each op type, memory waits, time with the GPU pools off.
- Every 15 s: `sample` for 2 s. Idle wait symbols are left out; CPU time is attributed by symbol and by
  the call subtree of each candidate function.
- From the patch: texture pool hits and misses, and timers around each candidate (calls, total, min,
  mean, max). The minimum over the calls of a run is the min-of-K timing of that function on real frames.
  The timers add a mutex per call, on calls of a millisecond or more.
- `blit_bench.swift`: the bandwidth of a texture-to-buffer blit, min of 30.

| candidate | measured by |
|---|---|
| Release the CPU slot while waiting for the GPU (held) | `gpu.cpuslot.*`, `cpu.wait_for_cpu_slot`, `cpu.queue_depth_at_ask.n` |
| AKAZE CPU steps in parallel (held) | `akaze.*` |
| arm64 median, warp, coverage, band merge (held) | `median.cpu`, `warp.*`, `coverage.cpu`, `earth.band_merge_cpu` |
| Coverage warps after a GPU star merge, cloud-aware on | `cloud.coverage_after_gpu_star_merge` |
| FFT buffers per tile in the cloud velocity search | `cloud.searchTile`, allocation share of its samples |
| Pyramids copied from texture to buffer | `pyramid.blit.bytes` over the blit bandwidth, `pyramid.memcpy` |
| Keypoint detector tails on the GPU | `sift.total` less `sift.pyramid.*`, `akaze.*` |
| Two planes filled before each GPU merge and never read | `planes.filled_before_gpu_merge` |
| Horizon masks decoded many times | `decode.horizon_mask` calls over `.distinct` |
| Consensus masks written and not read | `consensus_mask.write` |
