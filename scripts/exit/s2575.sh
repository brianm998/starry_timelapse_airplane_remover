#!/bin/bash
# Exit check for s2575 (task #2504): the branch tier of opencv/ci_release_asset.sh, with a stub gh.
set -e
cd "$(dirname "$0")/../.."
bash opencv/tests/test_ci_release_asset.sh
python3 -c "import yaml;yaml.safe_load(open('.github/workflows/mason-run.yml'))"
