# 3706: Releasing outlier groups never creates the decision file for classifier decisions

Decision: `releaseOutlierGroups()` writes `OutlierGroupPaintData.json` only with `writeOutlierGroupFiles`
on, when the file already exists, or when a decision is `.userSelected`. Otherwise the decisions stay in the
processor and are given back to the groups at the next load; they are dropped when the groups are replaced.

This keeps #458 (3436: a finish never creates the file) and #3508's promise that release and reload change
nothing within a session. A later session finds such groups undecided, as it did before #3508.

Rejected: deciding the fixture's groups in the Gherkin features (hides the change against #458), and only
not saving at release (the reload would lose the classifier's decisions).
