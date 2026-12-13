# 2324: raise the GUI suite timeout instead of caching

Decision: test-gui and build-gui get `timeout = "75m"` (was 45m).

Why: a cold run is the failure case, and it needs ~35 min for the prebuild plus the StarCore
compile and tests. Caching (actions/cache of the prebuild / SwiftPM products) needs workflow
edits MASON cannot make from a task branch. No other timeout caps the job in `.mason/`.

Follow-up: measure a cold run, then consider a cache keyed on the sources.
