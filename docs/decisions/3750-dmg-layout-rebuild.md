# The DMG layout is applied by a second jpackage run

2026-12-25, task #3960. Replaces the DMG line of decision 0303.

## Decision

`packageDmg` / `packageReleaseDmg` are followed by a `jpackage --type dmg --app-image` run over the `.app` they built,
with `--resource-dir star-desktop/packaging/dmg`, whose `.dmg` replaces the plugin's.

## Why

Compose 1.7.3 offers no way to give its own run the directory:

- `jpackageResources` is a read-only Provider. The reflection cast to `DirectoryProperty` always failed.
- The task empties that directory inside its action, so files copied in beforehand are lost.
- `freeArgs` come before the plugin's `--resource-dir` on the command line, and jpackage takes the later one.

## Cost

About 30 s more on the macOS installer job (an estimate, not measured), and Finder is driven twice. A failed second
run does not fail the job: the plugin's `.dmg` ships with the default layout and a `star:` warning.

A Compose upgrade that changes what it passes to jpackage for a DMG (a licence file, an install directory) must be
matched in `fixDmgLayout`.
