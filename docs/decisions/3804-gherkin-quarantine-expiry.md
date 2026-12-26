# 3804 — Quarantine entries expire, red only in the full run on develop

Extends 2206. A `"needed"` ticket is allowed 7 days from `since`; any entry 30 days from `since` or from `renewed`. `renewed` does
not extend the ticket deadline.

Expiry depends on the calendar, not on the change under test, so it fails only the full run on develop (`workflow_dispatch`, not
smoke, no `features` input), in a separate `quarantine expiry` job that no leg needs. Smoke, branch and narrowed runs warn.
Structural errors in the file still fail everywhere. While an entry is expired the nightly is not green, so MASON's CI watch files
it and the nightly keeps dispatching on each new tip.
