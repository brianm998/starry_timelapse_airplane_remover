# 3677: Releasing outlier groups never creates a decision file a finish would not

Decision: `releaseOutlierGroups()` follows the finish rule (#458): it saves decisions only with
`writeOutlierGroupFiles` or over an existing `OutlierGroupPaintData.json`. Otherwise it holds them in
memory, by group id, and applies them when the groups are loaded again. A decision file written in the
meantime wins. The count fallback for a missing `OutlierCounts.json` writes only the counts in that case.

Trade-off: unsaved classifier decisions last as long as the process, as they did before groups were released.
User edits are unaffected: they are saved whatever the option says.
