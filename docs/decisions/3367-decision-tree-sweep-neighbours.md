# 3367: One decision tree sweep for both clients, with the neighbouring frames loaded

Decision: the all-frames loop lives in StarCore (`applyDecisionTreeSweep`) and the mac gui and the daemon
both call it, so they cannot judge differently. A value that depends on a neighbouring frame is not cached
while that frame's groups are not in memory. The daemon releases only the groups the sweep itself loaded.

Not verified: how many decisions flip on a real reopened sequence was not measured, and nothing was
reproduced in a running client. The evidence is the unit and daemon tests on three synthetic frames.

Those tests compare decisions by `RemoveReason.name`, because its `==` is false for two "keep"
classifier decisions.
