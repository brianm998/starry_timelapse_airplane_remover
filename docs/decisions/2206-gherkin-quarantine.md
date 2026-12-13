# 2206 — Quarantine known-red Gherkin ui features, report only

A red `ui` shard every night hides new regressions. Known reds (at least 2 failures in the last 10 nightly runs on a leg, not a
fixed harness cause) go in `gherkin/quarantine.json`. They still run; their failure is a warning. Everything else stays red.
An entry with `"ticket": "needed"` warns every night until the owner files the ticket. Removing the entry is the last step of a fix.
