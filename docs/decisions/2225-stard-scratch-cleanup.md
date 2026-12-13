# 2225: stard removes session scratch folders on close and sweeps abandoned ones at start

## Problem
Every Star Desktop open made `~/.star-scratch/<uuid>/` holding full-size JPEG copies of the user's frames, and nothing
ever removed it. `PRIVACY.md` claimed temporary files are cleaned up automatically, and that no crash report is ever
sent with a help request, although the attached engine log carries the previous run's crash report.

## Decision
- `Session.close()` removes the folder as its last write-side step. If the session's output or `config.json` lives
  inside it (a client sent an empty `output_path`), only the scratch-only parts are removed, so user output and the
  file Recents points at survive.
- A `.stard-pid` owner file lets the startup sweep tell an abandoned folder from one a second live daemon uses. Only
  UUID-named folders are considered, so `logs/` is never touched; folders holding `output` are kept.
- `PRIVACY.md` is reworded rather than stripping crash reports from logs: the report is what makes a help log useful
  after a crash, and stripping it would need parsing in two clients.
- `scratchSessionDir` and `configJsonPath` are `nonisolated let`: they never change, and reading them synchronously
  from the test module otherwise fails to compile.

## Not done
Windows liveness: `StaleTempFiles.processIsAlive` always answers true there, so the sweep never removes a folder
with a pid file on Windows; a normal close still removes it.
