# 3775: GPU merge is on by default only with unified memory

Decision: `Config.useGPUForMerge` defaults to on only when the Metal device has unified memory
(`GPUCapability.mergeOnByDefault`). The GPU merge has not been measured on a discrete GPU and can lock
the machine up. The owner changed only the default: a sequence or preference that says on stays on,
and the setting stays available. `useGPUForSIFT` and `useGPUForAKAZE` keep their defaults.

Trade-off: a discrete GPU that would merge safely now needs the setting turned on by hand.
