# 2574 Retain eight star release drafts

Record the owner's December 11, 2026 decision in the star train as
`[train.drafts]` with `keep = 8`. The explicit cap lets MASON prune older GitHub
drafts as nightly builds add new ones. The star registration owns the 01:00
nightly schedule, so the train has no repository schedule.

Land the protected manifest through MASON's approval workflow after the
running daemon has taken an update containing MASON #2524 (`b4f606e658`)
or equivalent support. The offline check verifies that draft retention is the
only manifest change. The live pipeline verifies version selection against
unchanged release history with the candidate as the registered base.
See [stage s2818](../stages/s2818.md).
