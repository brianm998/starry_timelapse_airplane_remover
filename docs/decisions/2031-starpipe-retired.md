# 2031: starpipe is retired, MASON is the only pipeline

Context: after #2204 nothing outside `pipeline/` called starpipe, and its daemon had not run since 2026-11-12.

Decision: `pipeline/` (starpipe and its monitor app) is deleted. Nothing star-specific that is still needed was found only there.

What replaced each part:
- Engine, daemon, db, train, landing, land, ship, tickets, plan, watch, selfupdate, pause, notify, digest: `mason task`, `mason task submit`, masond, `mason pause`, `[watch.ci]` in `.mason/mason.toml`.
- agent, prompts, contracts, guards, trust: `.mason/prompts/` and MASON's own stages.
- heavy, idle, hook `heavy_wrap.py`, `adapter_star.py` `HEAVY_PATTERN`, `job_class`, `drives_display`: `mason run --needs <class>` and `mason hook bash`.
- `adapter_star.py` `ARTIFACT_LINKS`: `.mason/scripts/link-artifacts.sh`. `LOCAL_SIGNING`: `.mason/scripts/xcodebuild-signed.sh`, `sign-gui-builds.py`.
- `RULES` (impact map) and shards/checks: the `[suite.*]` and path tables of `.mason/mason.toml`, `.mason/scripts/shards.py`.
- nightly, gherkin_nightly, gallery: the Gherkin workflows and `.mason/scripts/gallery.sh`.
- shims (`caffeinate`, `xcodebuild`): `.mason/shims/`.
- monitor app (`pipeline/monitor`): dead with the daemon; its `build-monitor` and `test-monitor` suites are removed.
- The pr-gate `static` job no longer runs pipeline ruff, pyright and pytest; it lints `.mason/extensions` with ruff.

Consequence: the owner removes `~/Library/LaunchAgents/com.brianm998.starpiped.plist` and `~/.star-pipeline/` by hand, after a backup.
