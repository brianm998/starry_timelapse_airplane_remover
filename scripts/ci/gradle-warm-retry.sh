#!/usr/bin/env bash
# Warm star-desktop's Gradle dependencies (protoc included), retrying with backoff: Maven Central sometimes answers 429 for a while
# on shared runners, and Gradle itself does not retry that download. A later per-feature gradle run then finds protoc in ~/.gradle.
# Set GRADLE_WARM_CMD to override the command (a dry run), GRADLE_WARM_SLEEP_SCALE=0 to skip the waits.
set -u
cd "$(dirname "$0")/../../star-desktop" || exit 1
cmd="${GRADLE_WARM_CMD:-./gradlew generateProto --no-daemon}"
scale="${GRADLE_WARM_SLEEP_SCALE:-1}"
for attempt in 1 2 3 4; do
  if bash -c "$cmd"; then exit 0; fi
  if [ "$attempt" -eq 4 ]; then break; fi
  d=$((attempt * 20 * scale))
  echo "::warning::gradle warm-up failed (attempt $attempt of 4); retrying in ${d}s"
  sleep "$d"
done
exit 1
