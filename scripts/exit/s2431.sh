#!/bin/bash
# Exit check for s2431 (task #2463): the Gherkin quarantine.
set -e
cd "$(dirname "$0")/../.."
python3 gherkin/check-quarantine.py >/dev/null
shellcheck -S warning gherkin/prove-xctest-features.sh gherkin/run-desktop-features.sh gherkin/summarize-desktop-features.sh gherkin/quarantine-env.sh
pipx run pytest -q gherkin/tests
