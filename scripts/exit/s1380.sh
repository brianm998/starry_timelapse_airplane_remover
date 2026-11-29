#!/usr/bin/env bash
# s1380 exit check for task #1379: the narrowed test-StarCore command writes its XCTest xunit file.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(git rev-parse --show-toplevel)"
[ "$(grep -c '^narrow_command.*--disable-swift-testing' .mason/mason.toml)" -ge 3 ]
rm -f .build/test-StarCore.xml
swift test --disable-build-manifest-caching --package-path StarCore --parallel --disable-swift-testing \
  --xunit-output .build/test-StarCore.xml --filter StarCoreTests.PixelatedImageTests
test -s .build/test-StarCore.xml
grep -c "<testcase" .build/test-StarCore.xml
