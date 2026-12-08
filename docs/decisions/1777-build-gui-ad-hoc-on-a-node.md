# build-gui on a node without a signing certificate (task #2018)

`[suite.build-gui]` has `remote = false`, yet the test step dispatched it to node marmot, which has no
Apple Development certificate; it failed at signing before compiling. Honouring `remote = false` when the
test step dispatches impact-selected suites is MASON's code, not this repo's (filed as a proposal).

In this repo the base already made the suite survive that: `xcodebuild-signed.sh` signs ad hoc when no
usable Apple Development identity exists, `check-gui-signing.sh` skips its team checks, and `build-gui.sh`
prepares the checkout. Those landed (build-gui may run on a node or a GitHub runner) while this task was
open, so this task adds no script of its own. On the owner's Mac nothing changes; `remote = false` and the
nodes pin test are unchanged.
