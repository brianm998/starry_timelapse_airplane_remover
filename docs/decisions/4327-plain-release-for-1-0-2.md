# 4327 — A plain release/1.0.2 beside MASON's release/1.0.2-N

Decision (owner, 2026-12-29): 1.0.2 also gets a plain tag, `release/1.0.2`. Decision 2334 otherwise stands: MASON keeps building and tagging `release/{version}-{build}`, and `tag` in `.mason/release.toml` does not change.

Why two releases: installed copies up to and including 1.0.1 read only `release/X.Y.Z`, so they are never offered a `release/X.Y.Z-N`. MASON's own release is not retagged, because MASON finds its draft by tag and puts a changed tag back. A second release with the same commit, title, notes and files leaves it alone.

Only 1.0.2 needs this. Copies read GitHub's whole release list, and 1.0.2 reads both forms, so one plain release moves them to it and they find every later tag themselves.

No tag push starts `cli.yml` or `kotlin-client.yml` any more. Before, publishing a plain tag would have built everything again, uploaded a second TestFlight build and then failed at `upload-release-assets.sh`, which wants a draft. GitHub uses the workflow files of the tagged commit, so 1.0.2 must be built from a develop that has this change; the script refuses otherwise.

## Steps for the owner

From a checkout of develop, with `gh` signed in:

1. After this change has landed, build 1.0.2 with MASON (`mason release start star`).
2. Publish MASON's draft `release/1.0.2-N`.
3. Run `scripts/plain-release.sh release/1.0.2-N`. It only checks, and prints what it would do.
4. Read its output.
5. Run `scripts/plain-release.sh release/1.0.2-N --publish`.

It creates a draft `release/1.0.2`, uploads the files, compares names and sizes, and only then publishes it, not marked Latest, so MASON's release stays GitHub's Latest. If it stops before that, nothing is published and it prints the command that removes the draft.
