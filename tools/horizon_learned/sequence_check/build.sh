#!/bin/bash
# Build the replay tool against this checkout's StarCore. Run from the repository root, with the artifacts linked
# (.mason/scripts/link-artifacts.sh). StarCpp links ../opencv/lib/macos/libopencv2.a, a path relative to the package being
# built that suits only packages at the root, so an ignored link makes it right here too.
set -e
ln -sfn ../../opencv tools/horizon_learned/opencv
~/.config/mason/bin/mason run --needs compile --label sequence-check-build -- swift build -c release -Xswiftc -enable-testing \
  --package-path "$PWD/tools/horizon_learned/sequence_check"
