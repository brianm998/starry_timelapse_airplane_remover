# 2028: star uses mason directly

Context: a session followed CLAUDE.md's `starpipe land` and landed 3 commits untested after its suites waited 10.5 h.

Decision: sessions, scripts and docs call `mason`; `pipeline/` is only waiting for its deletion.

Why: one queue, one landing path, and nothing reaches `develop` outside the pipeline.

Consequence: the `[hook.bash]` table waits for MASON's definition parser; until then the signed-`xcodebuild` rewrite is not applied by the hook.
