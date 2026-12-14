#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."

STAR_USE_GPU_FOR_MERGE=0 python3 - <<'PY'
import re
import subprocess
import tomllib
from pathlib import Path

config = tomllib.loads(Path(".mason/release.toml").read_text())
assert config["schema"] == 1
train, = config["train"]
assert train["name"] == "star"
assert train["legacy_tags"] == ["release/{version}"]
assert train["tag"] == "release/{version}-{build}"
assert "drafts" not in train and "schedule" not in train

rule, = train["version"]["files"]
matches = [
    match.group(1)
    for line in Path(rule["path"]).read_text().splitlines()
    if (match := re.search(rule["pattern"], line))
]
assert matches == ["1.0.0"], matches
tags = subprocess.check_output(["git", "tag", "--list", "release/*"], text=True).splitlines()
assert "release/1.0.0" in tags
assert not any(tag == "release/1.0.1" or tag.startswith("release/1.0.1-") for tag in tags)
assert train["build"] == {"input": "build", "floor": 0}
print("One version match at 1.0.0; local release tags support 1.0.1 build 1.")

github = train["github"]
assert github["workflows"] == [
    {"file": ".github/workflows/cli.yml", "required": True},
    {"file": ".github/workflows/kotlin-client.yml", "required": True},
]
assets = []
credentials = set()
for workflow in github["workflows"]:
    workflow_text = Path(workflow["file"]).read_text()
    dispatch = workflow_text.split("  workflow_dispatch:\n", 1)[1].split("\njobs:", 1)[0]
    for key in ("version", "build", "dry_run"):
        assert github[key] == key and re.search(rf"^      {key}:$", dispatch, re.M)
    block = workflow_text.split("# EXPECTED-ASSETS-BEGIN", 1)[1].split("# EXPECTED-ASSETS-END", 1)[0]
    assets.extend(name.replace("@VER@", "{version}") for name in re.findall(r"\S+@VER@\S+", block))
    credentials.update(
        (name, "env:release-signing")
        for name in re.findall(r"\bsecrets\.([A-Z_][A-Z_0-9]*)", workflow_text)
        if name != "GITHUB_TOKEN"  # GitHub provides this token to each run.
    )
    credentials.update(
        (name, "var") for name in re.findall(r"\bvars\.([A-Z_][A-Z_0-9]*)", workflow_text)
    )
assert sorted(assets) == sorted(train["assets"]["patterns"]) and len(assets) == 8
assert sorted(credentials) == sorted((item["name"], item["scope"]) for item in train["secrets"])
assert len(credentials) == 11
print("Both required workflows match the dispatch inputs, eight assets, and eleven credential names.")
PY
