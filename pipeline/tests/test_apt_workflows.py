"""Static checks that every workflow installs apt packages through the retrying script (the YAML is read as text)."""

from __future__ import annotations

import re
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
WORKFLOWS = REPO / ".github" / "workflows"
SCRIPT = "scripts/ci/apt-install-retry.sh"
DIRECT_APT = re.compile(r"\bapt-get\b.*\b(update|install)\b|\bapt (update|install)\b")

CMAKE = ["cmake", "make", "git", "pkg-config", "perl"]
LIBS = ["libeigen3-dev", "zlib1g-dev", "libpng-dev", "libtiff-dev", "libjpeg-dev"]
CURL = "libcurl4-openssl-dev"
# workflow -> (the name of its apt step, the packages that step installs)
STEPS: dict[str, tuple[str, list[str]]] = {
    "wgpu": ("Install apt prerequisites", [*CMAKE, *LIBS, CURL, "mesa-vulkan-drivers", "libvulkan1", "vulkan-tools"]),
    "removal-measure": ("Install apt prerequisites", [*CMAKE, "dpkg-dev", "zip", *LIBS, CURL]),
    "ffmpeg": (
        "Install build dependencies",
        ["nasm", "pkg-config", "libx264-dev", "libx265-dev", "libvpx-dev", "libmp3lame-dev", "libopus-dev", "libnuma-dev"],
    ),
    "pr-gate": ("Install apt prerequisites", [*CMAKE, *LIBS, CURL]),
    "ffmpeg-gpu": (
        "Install build tools",
        ["build-essential", "nasm", "pkg-config", "cmake", "meson", "ninja-build", "git", "curl", "xz-utils", "ca-certificates"],
    ),
    "cli": ("Install apt prerequisites", [*CMAKE, "dpkg-dev", "zip", *LIBS, CURL]),
    "opencv": ("Install apt prerequisites", [*CMAKE, *LIBS]),
}


def step_run_words(workflow: str, step: str) -> list[str]:
    """The words of the `run: |` block that calls the script, in a step of that name, with `\\` continuations joined.

    Several jobs may have a step of the same name (one per platform); exactly one of them calls the script.
    """
    text = (WORKFLOWS / f"{workflow}.yml").read_text()
    blocks = re.findall(
        rf"^ +- name: {re.escape(step)}\n(?: {{8}}if:.*\n)? {{8}}run: \|\n((?: {{10}}.*\n)+)", text, re.MULTILINE
    )
    calls = [block for block in blocks if SCRIPT in block]
    assert len(calls) == 1, f"{workflow}.yml: {len(calls)} steps named {step!r} call {SCRIPT}"
    return calls[0].replace("\\\n", " ").split()


def test_no_workflow_runs_apt_directly() -> None:
    found = [
        f"{path.name}:{number}: {line.strip()}"
        for path in sorted(WORKFLOWS.glob("*.yml"))
        for number, line in enumerate(path.read_text().splitlines(), 1)
        if not line.lstrip().startswith("#") and DIRECT_APT.search(line)
    ]
    assert found == []


@pytest.mark.parametrize("workflow", STEPS)
def test_apt_step_installs_its_packages_through_the_retry_script(workflow: str) -> None:
    step, packages = STEPS[workflow]
    assert step_run_words(workflow, step) == [SCRIPT, *packages]


@pytest.mark.parametrize("workflow", ["wgpu", "ffmpeg-gpu", "kotlin-client", "gherkin-smoke"])
def test_paths_filters_include_the_retry_script(workflow: str) -> None:
    text = (WORKFLOWS / f"{workflow}.yml").read_text()
    for event in ("push", "pull_request"):
        m = re.search(rf"^  {event}:\n((?:    .*\n)+)", text, re.MULTILINE)
        assert m, f"{workflow}.yml has no {event} trigger"
        assert f"'{SCRIPT}'" in m.group(1), f"{workflow}.yml {event} paths miss {SCRIPT}"
