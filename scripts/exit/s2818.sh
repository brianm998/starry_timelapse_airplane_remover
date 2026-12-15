#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."

# Pass the pre-change commit explicitly once origin/develop includes the cap.
STAR_USE_GPU_FOR_MERGE=0 python3 - "${1:-origin/develop}" <<'PY'
import subprocess
import sys
import tomllib
from pathlib import Path

path = ".mason/release.toml"
base_ref = sys.argv[1]
base = tomllib.loads(subprocess.check_output(
    ["git", "show", f"{base_ref}:{path}"], text=True
))
candidate = tomllib.loads(Path(path).read_text(encoding="utf-8"))

assert type(candidate["schema"]) is int and candidate["schema"] == 1, "Expected schema 1"
train, = candidate["train"]
assert train["name"] == "star", "Expected the sole train to be star"
assert "schedule" not in train, "The registration owns the nightly schedule"
drafts = train.pop("drafts")
assert drafts == {"keep": 8} and type(drafts["keep"]) is int, "Expected integer drafts.keep = 8"
assert "drafts" not in base["train"][0], "Use a pre-change base ref"
assert candidate == base, "The rest of the manifest must match the pre-change base"
print(f"star retains eight drafts, has no repository schedule, and otherwise matches {base_ref}.")
PY
