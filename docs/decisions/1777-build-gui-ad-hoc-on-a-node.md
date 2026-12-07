# build-gui falls back to ad hoc signing on a node (task #2018)

`[suite.build-gui]` has `remote = false`, yet the test step dispatched it to node marmot, which has no
Apple Development certificate; it failed at signing before compiling. Honouring `remote = false` when the
test step dispatches impact-selected suites is MASON's code, not this repo's (filed as a proposal).

Here, `.mason/scripts/sign-identity.sh` picks the identity: an explicit `STAR_TEST_SIGN_IDENTITY` wins;
on a MASON node (`MASON_NODE=1`) with no Apple Development identity it prints `-` (ad hoc); otherwise
`Apple Development`. `xcodebuild-signed.sh` uses it, and the suite command exports the same choice so
`check-gui-signing.sh` skips its team checks for `-`. On the owner's Mac nothing changes. `remote = false`
and the nodes pin test are unchanged.

For the node build to succeed, `gui/videos` and the Debug `StarDecisionTrees` must exist in
`/Volumes/rp/git/star-artifacts` on marmot (decision 1129 saw build-gui build ad hoc there in 35 s).
