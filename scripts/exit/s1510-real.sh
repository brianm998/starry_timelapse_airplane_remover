#!/usr/bin/env bash
# s1510 (task #1521), against the real tools: one class of each suite, then a query per target. Builds all
# five suites with coverage, so queue it:
#   pipeline/bin/starpipe heavy -- scripts/exit/s1510-real.sh
# The gui runs one starTests class, off screen. The CPU median merge is forced by the generator.
set -euo pipefail
cd "$(dirname "$0")/../.."
export STAR_USE_GPU_FOR_MERGE=0
out=.build/test-impact-exit
python3 scripts/ci/test_impact_map.py generate --out "$out" \
  --only ConfigRoundTripTests --only ConfigOverridesTests --only MappingTests --only IdRegistryTests \
  --only com.star.desktop.ui.app.IdRegistryTest
python3 - "$out" <<'PY'
import json, subprocess, sys

out = sys.argv[1]
targets = {
    "test-StarCore": "StarCore/Sources/",
    "test-cli": "cli/Sources/",
    "test-daemon": "daemon/Sources/",
    "test-gui": "gui/star/",
    "test-desktop": "star-desktop/src/main/kotlin/",
}
for suite, prefix in targets.items():
    with open(f"{out}/{suite}.json") as f:
        found = json.load(f)
    assert not found["incomplete"], (suite, found["incomplete"])
    # A line of the suite's own target that its class executed.
    path, line = next(
        (path, first)
        for path, ranges in sorted(found["files"].items())
        if path.startswith(prefix)
        for first, _, number in ranges
        if found["sets"][number]
    )
    answer = subprocess.run(
        [sys.executable, "scripts/ci/test_impact_map.py", "query", "--map-dir", out, f"{path}:{line}"],
        capture_output=True, text=True, check=True,
    ).stdout
    print(f"{path}:{line}\n{answer}")
    assert any(f"{suite} @" in row and found["classes"][0] in row for row in answer.splitlines()), suite
print("s1510-real OK")
PY
