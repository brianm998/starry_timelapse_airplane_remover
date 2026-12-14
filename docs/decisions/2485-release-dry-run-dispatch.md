# 2485 — Dispatch MASON release builds once

MASON dispatches dry runs on `develop` before it creates a version bump commit. The resolver validates the dispatch version and build formats and logs the checkout version. Real dispatches still require the matching tag ref, and real dispatches and tag pushes still validate against `StarCore/version.pl`.

Packaging scripts may use the checkout version in filenames. Both release upload jobs skip dry runs, including the input-version asset checks within those jobs. The CLI App Store path uses its existing dry-run archive or export mode.

GitHub processes tag patterns in order. The positive `release/*` pattern includes legacy tags such as `release/1.0.0`. The later `!release/*-*` excludes tags such as `release/1.0.1-5`, so MASON's explicit dispatch is the only trigger for that build. [GitHub tag filter rules](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax#onpushbranchestagsbranches-ignoretags-ignore)

Local regression checks passed. The [stage note](../stages/s2710.md) tracks the two live dispatches and their run links after landing.
