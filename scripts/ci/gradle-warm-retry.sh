#!/usr/bin/env bash
# Warm star-desktop's Gradle build in two steps.
# 1. Download the dependencies (plugins, protoc, the Kotlin compiler and every classpath, junit's launcher and engines), retrying with backoff: Maven Central
#    sometimes answers 429 for a while on shared runners, and Gradle itself does not retry that download. Waits are 30/60/90/120s (~5 min), longer than a
#    ~3 minute Maven 429 window. A later per-feature gradle run then finds protoc in ~/.gradle. This step compiles nothing.
# 2. Compile main, test and gherkinTest once: a compile error fails at once, with the compiler's message.
# GRADLE_WARM_FLAGS adds flags to both default commands.
# Set GRADLE_WARM_CMD / GRADLE_COMPILE_CMD to override them (a dry run), GRADLE_WARM_SLEEP_SCALE=0 to skip the waits.
set -u
cd "$(dirname "$0")/../../star-desktop" || exit 1
download="${GRADLE_WARM_CMD:-./gradlew resolveDependencies --no-daemon ${GRADLE_WARM_FLAGS:-}}"
compile="${GRADLE_COMPILE_CMD:-./gradlew generateProto compileKotlin compileTestKotlin compileGherkinTestKotlin --no-daemon ${GRADLE_WARM_FLAGS:-}}"
scale="${GRADLE_WARM_SLEEP_SCALE:-1}"
for attempt in 1 2 3 4 5; do
  if bash -c "$download"; then
    bash -c "$compile"
    exit
  fi
  if [ "$attempt" -eq 5 ]; then break; fi
  d=$((attempt * 30 * scale))
  echo "::warning::gradle dependency download failed (attempt $attempt of 5); retrying in ${d}s"
  sleep "$d"
done
exit 1
