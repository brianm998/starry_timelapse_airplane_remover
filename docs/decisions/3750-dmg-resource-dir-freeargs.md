# The DMG tasks get jpackage's --resource-dir through freeArgs

2026-12-26, task #3960. Replaces the DMG line of decision 0303.

## Decision

`star-desktop/build.gradle.kts` adds `--resource-dir star-desktop/packaging/dmg` to the `freeArgs` of the DMG package
tasks (`packageDmg` / `packageReleaseDmg`). The plugin's own jpackage run makes the `.dmg`.

## Why

- Under Compose 1.13.0 the plugin passes `--resource-dir` only when it builds the app image. A DMG task is given the
  built `.app`, so ours is the only one on its command line.
- `jpackageResources` is a read-only Provider, so the old reflection cast to `DirectoryProperty` always failed.
- jpackage silently uses its default for a resource it does not find. The tasks therefore set `verbose` and log a
  `star:` warning unless jpackage reports taking both the background and the setup script from the directory. A
  warning does not fail the job.

A Compose upgrade must check that it still passes no `--resource-dir` of its own for a DMG. If it does, the later of the
two on the command line wins, and freeArgs come first.
