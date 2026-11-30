# 1445 — Horizon corpus drain

- Standard library Python for `/usr/bin/python3` (3.9). The token is read from the Keychain and added as an
  unredirected header, so the signed host an asset download redirects to never sees it.
- A command schedule runs in a temporary worktree, so the drain passes `--manifest` pointing at the main
  checkout (the default would be lost with the worktree), and builds the bench into a cache folder. The build
  starts empty whenever the sources change, because a SwiftPM build folder remembers the worktree that filled it.
- A bad submission is marked in its comment and not downloaded again, so an hourly schedule does not fetch
  gigabytes forever. Other failures retry.
- A pass exits 1 when it reports a new failure; a repeat of one already commented exits 0.
- An error comment is keyed on what was attempted and the first line of the error, which names the failed
  step: tool output differs on every pass and would otherwise add a comment every hour.
- Comment markers count only from the repository's owner, members and collaborators.
- A release whose issue is closed is left alone unless its id is already in the corpus: closing by hand does
  not delete data.
