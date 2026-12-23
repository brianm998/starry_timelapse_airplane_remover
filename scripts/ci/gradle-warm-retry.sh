#!/usr/bin/env bash
# Warm star-desktop's Gradle dependencies (protoc, the Kotlin compiler, the compile classpaths and the test runtime classpaths with the junit launcher/engines), retrying with backoff: Maven Central sometimes answers 429 for a while
# on shared runners, and Gradle itself does not retry that download. A later per-feature gradle run then finds protoc in ~/.gradle.
# Waits are 30/60/90/120s (~5 min), longer than a ~3 minute Maven 429 window.
# GRADLE_WARM_FLAGS adds flags to the default command.
# Set GRADLE_WARM_CMD to override the command (a dry run), GRADLE_WARM_SLEEP_SCALE=0 to skip the waits.
set -u
cd "$(dirname "$0")/../../star-desktop" || exit 1
cmd="${GRADLE_WARM_CMD:-./gradlew generateProto compileKotlin compileGherkinTestKotlin resolveTestRuntimeClasspaths --no-daemon ${GRADLE_WARM_FLAGS:-}}"
scale="${GRADLE_WARM_SLEEP_SCALE:-1}"
for attempt in 1 2 3 4 5; do
  if bash -c "$cmd"; then exit 0; fi
  if [ "$attempt" -eq 5 ]; then break; fi
  d=$((attempt * 30 * scale))
  echo "::warning::gradle warm-up failed (attempt $attempt of 5); retrying in ${d}s"
  sleep "$d"
done
exit 1
