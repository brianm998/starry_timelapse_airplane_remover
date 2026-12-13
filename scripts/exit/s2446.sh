#!/usr/bin/env bash
# s2446 exit check for task #2443: the shared disk-space vector and the pixel-sized estimate.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
grep -q '"intermediateBytesPerPixel"' gherkin/ui/vectors/constants.json
grep -q 'intermediateBytesPerPixel' StarCore/Sources/StarCore/DiskSpaceCheck.swift
grep -q 'INTERMEDIATE_BYTES_PER_PIXEL' star-desktop/src/main/kotlin/com/star/desktop/domain/WorkingLocation.kt
grep -q 'width: checkConfig.imageWidth' cli/Sources/star/Processor.swift
cd StarCore && swift test --filter DiskSpaceCheckTests
echo "s2446 OK"
