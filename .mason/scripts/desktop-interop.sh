#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# The desktop client against a real engine (MASON's test-desktop-interop suite): builds stard, then runs
# InteropIntegrationTest, and only that class, on a scratch copy of the sequence the Gherkin features use. The
# tests write beside their sequence, so they never get the checkout's. stard's scratch folder is in the same temporary
# folder: a session with no output folder renders into it, and stard keeps such sessions, so ~/.star-scratch would only
# grow. Run from the top of the checkout.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
# star budgets against all of the machine's memory, and on a 256 GB Mac one stard passed MASON's 32 GB limit on a
# single process. This one is inherited by gradlew, the test JVM and every stard it starts.
export STAR_MEMORY_LIMIT_MB="${STAR_MEMORY_LIMIT_MB:-16384}"
bash .mason/scripts/link-artifacts.sh
bash .mason/scripts/seed-swiftpm.sh daemon
swift build --disable-build-manifest-caching --skip-update --package-path daemon -c release

work=$(mktemp -d "${TMPDIR:-/tmp}/star-desktop-interop.XXXXXX")
trap 'rm -rf "$work"' EXIT
cp -R test_data/test_a7sii_10 "$work/"

# The video tests need the engine to find an ffmpeg, which a development stard has none beside.
if [ -x external_binaries/bin/ffmpeg ]; then export STAR_FFMPEG_DIR="$PWD/external_binaries/bin"; fi

# An earlier run's results must not be read as this one's when the build fails before any test.
rm -f star-desktop/build/test-results/test-all.xml
JAVA_HOME=$(.mason/scripts/desktop-java-home.sh)
export JAVA_HOME
star-desktop/gradlew -p star-desktop test --tests com.star.desktop.engine.InteropIntegrationTest --rerun --no-daemon \
  -Dstar.it.seq="$work/test_a7sii_10" -Dstar.it.process=true -Dstar.it.scratch="$work/scratch" \
  -Dstar.stard.path="$PWD/daemon/.build/release/stard"
