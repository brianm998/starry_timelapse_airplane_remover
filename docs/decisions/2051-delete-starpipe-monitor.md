# 2051: delete the starpipe monitor app

Context: decision 2031 kept `pipeline/monitor` because MASON tests a branch with the base's definition, and develop still listed `build-monitor`.

Decision: with those suites gone from develop's `.mason/mason.toml`, `pipeline/monitor` is deleted. Nothing is tracked under `pipeline/`.
