# 3797: a GPU device error turns GPU merge off for the rest of the run

Decision: out of memory, device removed, timeout, page fault or access revoked on any command buffer,
or one that has not finished 120 s after commit, turns GPU merge (and its warp) off until the next run
starts. Other errors only fall back for that call. Nothing is saved: the setting stays on. This is
separate from `gpuMergeTurnedOff` (a run that died), on which clients turn the setting off.

Trade-offs: the SIFT and AKAZE pyramid builders are not turned off (they have their own settings),
although their device errors do turn merge off. In a process serving several sequences (stard), a
sequence being opened lets every one try the GPU again, at the cost of at most one more failure.
The wgpu backend does not latch.
