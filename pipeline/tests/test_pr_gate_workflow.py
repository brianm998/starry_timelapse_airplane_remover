"""The gate workflows cannot hide a failed `swift test` behind `| tee` (read as text: the pipeline has no YAML dependency).

GitHub runs a step with no `shell:` as `bash -e {0}`, without pipefail, so the step's status is tee's.
Only an explicit `shell: bash` adds `-o pipefail`.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from pathlib import Path

import pytest

WORKFLOWS = Path(__file__).resolve().parents[2] / ".github" / "workflows"

# The one step allowed to run without pipefail: the Linux StarCore tests crash (signal 4, in libFoundation), and the
# next step only warns. Remove this entry when `shell: bash` is added to that step.
EXCEPTIONS = {("pr-gate.yml", "linux", "StarCore tests")}

# every step that pipes `swift test` into tee, as (job, step name)
EXPECTED = {
    "pr-gate.yml": [("linux", "StarCore tests"), ("linux", "Daemon tests"), ("macos", "StarCore tests")],
    "macos-gate.yml": [("macos", "StarCore tests")],
}


@dataclass
class Step:
    job: str
    name: str
    lines: list[str]  # without comment lines

    @property
    def pipes_swift_test(self) -> bool:
        return re.search(r"swift test\b[^\n]*\|\s*tee\b", "\n".join(self.lines)) is not None

    @property
    def has_pipefail_shell(self) -> bool:
        return any(re.fullmatch(r"(      - |        )shell: bash\s*(#.*)?", line) for line in self.lines)


def steps(text: str) -> list[Step]:
    """Every step of every job: a job is a two-space key, a step starts with `      - `."""
    found: list[Step] = []
    job = ""
    current: Step | None = None
    for line in text.splitlines():
        if line.lstrip().startswith("#"):
            continue
        if m := re.match(r"  ([A-Za-z0-9_-]+):\s*$", line):
            job, current = m.group(1), None
        elif line.startswith("      - "):
            name = re.match(r"      - name:\s*(.*?)\s*$", line)
            current = Step(job, name.group(1) if name else "", [line])
            found.append(current)
        elif current:
            current.lines.append(line)
    return found


def piped_steps(text: str) -> list[Step]:
    return [s for s in steps(text) if s.pipes_swift_test]


@pytest.mark.parametrize("workflow", sorted(EXPECTED))
def test_every_piped_swift_test_step_is_found(workflow: str) -> None:
    found = piped_steps((WORKFLOWS / workflow).read_text())
    assert [(s.job, s.name) for s in found] == EXPECTED[workflow]


@pytest.mark.parametrize("workflow", sorted(EXPECTED))
def test_piped_swift_test_steps_run_with_pipefail(workflow: str) -> None:
    for step in piped_steps((WORKFLOWS / workflow).read_text()):
        key = (workflow, step.job, step.name)
        if key in EXCEPTIONS:
            assert not step.has_pipefail_shell, f"{key} now has shell: bash: remove it from EXCEPTIONS"
        else:
            assert step.has_pipefail_shell, f"{key} pipes swift test into tee without shell: bash"


def test_a_step_without_the_shell_is_detected() -> None:
    text = """jobs:
  linux:
    steps:
      - name: Guarded
        shell: bash
        run: swift test 2>&1 | tee a.log

      # shell: bash
      - name: Unguarded
        run: |
          swift test --package-path daemon 2>&1 | tee b.log
"""
    assert [(s.name, s.has_pipefail_shell) for s in piped_steps(text)] == [("Guarded", True), ("Unguarded", False)]
