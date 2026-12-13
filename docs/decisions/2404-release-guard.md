# 2404 — release-guard before every release job

A tag on any commit used to build, sign and draft. Now `release-guard` gates them. Choices:
- A no-op off tags (and a warning for `workflow_dispatch` from other than develop/main) so `needs:` is harmless.
- `release-upload` keeps `!cancelled()` and adds `needs.release-guard.result == 'success'`.
- Waiver format: `release-waivers/<version>.md` with `run: <id>|none -- <reason>` and `waive: <job substring> -- <reason>`; a line without a reason is refused.
- A pure `latestVersion` bump commit is checked through its parent; anything else in that commit means the commit itself.
- Not done: protected environment for secrets, action pinning (supply-chain ticket), Gherkin quarantine.
