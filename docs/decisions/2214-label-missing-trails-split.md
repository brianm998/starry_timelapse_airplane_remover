# 2214 — labelling the missing a7sii_10 trails is split from its tooling

Status: accepted (owner note on task #2473).

Labelling needs two star runs, crops and a visual judgement of each, which a develop step on the coordinator Mac
cannot do (star must not run here, and the 16-bit archive is not fetched). The owner chose to split it.

Decision: task #2473 adds only the tooling (`--collateral-crops-min-area`, `gherkin/unlabelled-components.py`,
`gherkin/measure-unlabelled.sh`). Label files, archives and `test_data/datasets.json` stay untouched, so the
generated forests' Gherkin results cannot move. A separate task, run where star can run, does the measurement, the
contact sheet, the label edits, the new archives and the manifest update; the owner uploads the archives.
