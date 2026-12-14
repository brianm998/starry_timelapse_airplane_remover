#!/usr/bin/env bash
# Local release regression checks for task #2766.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."

bash .github/scripts/test-resolve-release.sh
bash .github/scripts/test-upload-release-assets.sh
actionlint .github/workflows/cli.yml .github/workflows/kotlin-client.yml
