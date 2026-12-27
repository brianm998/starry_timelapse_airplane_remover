#!/usr/bin/env bash
# s2390 exit check for task #2343: the warm script's default command includes the task that resolves the test runtime classpaths (resolveDependencies since #4048).
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
grep -q resolveDependencies scripts/ci/gradle-warm-retry.sh || { echo "FAIL: warm script lacks the task"; exit 1; }
grep -q 'register("resolveDependencies")' star-desktop/build.gradle.kts || { echo "FAIL: task not registered"; exit 1; }
echo "s2390 OK"
