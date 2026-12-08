# 1797 — build-gui missing artifacts

`build-gui` calls `xcodebuild-signed.sh` directly, and a node slot lacks the gitignored Debug StarDecisionTrees and `gui/videos` media, so it failed. The handling that `gui-tests.sh` already had moved into `xcodebuild-signed.sh`, limited to `-project gui/star.xcodeproj` invocations so other callers are unchanged. `gui-tests.sh` keeps only the link-artifacts call.
