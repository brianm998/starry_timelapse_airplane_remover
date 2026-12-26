# 3747: The outlier-id image is dropped when the held groups change, not when one moves

Decision: `OutlierGroups` drops `outlierImageData` on any change to which groups it holds: a new or
replacement instance (`add`, `dumpInTrash`, `promoteFromTrash`), `add(blobs:within:)`, a razor that cuts,
a delete that removes, and `clear()`. The next query rebuilds it. Moving a held instance between members
and trash keeps it, as do `promoteDust` and edits that change nothing.

Why moves keep it: the image is about 80MB at 42MP, and bulk loops move groups one at a time and query in
between (`applyDecisionTreeToAutoSelectedOutliers` promotes and classifies each trashed group), so dropping
on a move would rebuild it once per group. For the same reason there is no `didSet` on `members` or `trash`.

Trade-off: the image gives shared pixels to a trashed group over a member. After a move, where the two
overlap, those pixels keep the label they had when the image was built. Groups that share no pixels are
unaffected.
