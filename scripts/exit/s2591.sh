#!/usr/bin/env bash
# s2591 exit check for task #2447: the protocol loose-end tests exist.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(git rev-parse --show-toplevel)"
grep -q aCallRegisteredWhileClosingFailsInsteadOfHanging star-desktop/src/test/kotlin/com/star/desktop/engine/StdioConnectionTest.kt
grep -q testDroppableItemsAreBoundedAndOthersAreNot daemon/Tests/StarDaemonTests/StdioTransportTests.swift
grep -q testAGarbageFrameMakesTheDaemonExit daemon/Tests/StarDaemonTests/DaemonIntegrationTests.swift
