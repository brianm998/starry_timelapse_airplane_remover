# 1710: shrink the corpus eval test, select the bench for StarCore changes

Decision: cut wide samples in the 8-bit/16-bit corpus test instead of disabling it, and add
`test-horizon_test_bench` to the StarCore, StarCpp and logging impact entries so horizon changes run it.
The suite and `min_tests = 48` are unchanged. Measured time is not recorded here; run_check reports it.
