# 2418: Rewrite the WGPU sigma-clipped median for D3D12 safety

Cause: unconfirmed. Suspects were the `while (j >= 0 && v[j] > key)` sort with an `i32` index of -1,
the `else break` in the clip loop and the mid-function early return. The rewrite removes all three
and keeps the arithmetic identical. This is a guess that only the Windows D3D12 CI job can confirm.
No sandbox fallback was added. If it stays red, dump the sorted `v[]` for the 3-value case.
