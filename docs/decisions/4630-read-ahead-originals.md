# Reading originals ahead is opt-in and off by default

- `STAR_READ_AHEAD_MB=N` turns it on; unset, 0 or not a number leaves runs as they were.
- Off by default because the USB measurement showed no saving (plans/APPLE_SILICON_IO.md): the
  run asks for most originals before the reader reaches them, and the wall time of the fixed
  sequence, where the reader did get ahead, moved within the noise. A memory-bound Mac, where the
  pages may be dropped before use, was not tested.
- Bound: bytes read and not yet asked for stay under min(N, half of free memory above the system
  floor less unrealized reservations), and it reads nothing under memory pressure. It reserves
  nothing on the `MemoryMonitor` ledger.
- Pages only: nothing is decoded or held by star.
- No setting, protocol or client change. Turning it on for slow volumes would need a measured gain
  first.
