# 2344: GPU merge CI test-count floor

Decision: the floor in gpu-merge.yml equals the real number of GPUOpsTests methods (11), kept as a
plain constant with a comment. Cause of the red: a stale floor of 17; no test was lost
(GPUDeviceBusyTests and GPUMergeForcedOffTests are separate classes the filter does not match).
