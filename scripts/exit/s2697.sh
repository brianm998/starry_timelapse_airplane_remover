#!/usr/bin/env bash
# Configuration checks for task #2726. Hosted cache proof is tracked in docs/stages/s2697.md.
set -euo pipefail
cd "$(dirname "$0")/../.."

python3 - <<'PY'
import re
from pathlib import Path

settings = Path("star-desktop/settings.gradle.kts").read_text()
mirror = 'maven("https://maven-central.storage-download.googleapis.com/maven2/")'
compose = 'maven("https://maven.pkg.jetbrains.space/public/p/compose/dev")'
repositories = [
    [line.strip() for line in block.strip().splitlines()]
    for block in re.findall(r"repositories\s*\{([^}]+)\}", settings)
]
assert repositories == [
    [mirror, "google()", "gradlePluginPortal()", "mavenCentral()", compose],
    [mirror, "google()", "mavenCentral()", compose],
], repositories

workflow = Path(".github/workflows/kotlin-client.yml").read_text()
writer = workflow.split("  build-test:\n", 1)[1].split("  release-guard:\n", 1)[0]
assert "os: [ubuntu-latest, windows-latest]" in writer
assert "working-directory: star-desktop" in writer
assert "cache-read-only: ${{ github.ref != 'refs/heads/develop' }}" in writer
assert "cache-cleanup: on-success" in writer
warmup = "shell: bash\n        run: bash ../scripts/ci/gradle-warm-retry.sh"
assert writer.index("cache-cleanup: on-success") < writer.index(warmup)
assert writer.index(warmup) < writer.index("./gradlew checkProtoSync --no-daemon")
assert writer.index("./gradlew checkProtoSync --no-daemon") < writer.index("./gradlew test --no-daemon")

gate = Path(".github/workflows/pr-gate.yml").read_text()
assert gate.count("run: scripts/ci/gradle-warm-retry.sh") == 2
print("Gradle mirror order and shared cache warm-up verified")
PY
