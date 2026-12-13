# 2322: wgpu Windows zip unpack

Decision: on Windows, `wgpu/fetch.sh` unpacks the release zip with System32's `tar.exe` (bsdtar), falling
back to python's `zipfile`, never Git's GNU tar. Why: GNU tar cannot read zips; the old comment assumed
`tar` was bsdtar. `unzip` stays first, so other platforms are unchanged.
