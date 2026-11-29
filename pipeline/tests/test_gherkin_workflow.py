"""Static checks on .github/workflows/gherkin.yml (read as text: the pipeline has no YAML dependency)."""

from __future__ import annotations

import os
import re
import subprocess
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
WORKFLOW = REPO / ".github" / "workflows" / "gherkin.yml"
APT_SCRIPT = REPO / "scripts" / "ci" / "apt-install-retry.sh"
APT_PACKAGES = [
    "cmake",
    "make",
    "git",
    "pkg-config",
    "perl",
    "dpkg-dev",
    "zip",
    "libeigen3-dev",
    "zlib1g-dev",
    "libpng-dev",
    "libtiff-dev",
    "libjpeg-dev",
    "libcurl4-openssl-dev",
]
APT_OPTS = "-o Acquire::Retries=3 -o Acquire::http::Timeout=30 -o Acquire::https::Timeout=30"


def job_text(name: str) -> str:
    """The text of one top-level job, from `  <name>:` to the next job (or the end)."""
    text = WORKFLOW.read_text()
    m = re.search(rf"^  {re.escape(name)}:\n(.*?)(?=^  [A-Za-z0-9_-]+:\n|\Z)", text, re.MULTILINE | re.DOTALL)
    assert m, f"job {name} not found in {WORKFLOW}"
    return m.group(1)


def job_if(name: str) -> str:
    """The job's `if:` expression, folded onto one line."""
    body = job_text(name)
    m = re.search(r"^    if:", body, re.MULTILINE)
    assert m, f"job {name} has no if:"
    lines = body[m.start() :].splitlines()
    first = lines[0].split("if:", 1)[1].strip()
    parts = [first] if first and first not in (">", ">-") else []
    for line in lines[1:]:
        if line.startswith("      "):
            parts.append(line.strip())
        else:
            break
    return " ".join(parts)


def job_needs(name: str) -> list[str]:
    m = re.search(r"^    needs:\s*\[(.*?)\]", job_text(name), re.MULTILINE)
    assert m, f"job {name} has no needs: [...]"
    return [n.strip() for n in m.group(1).split(",") if n.strip()]


@pytest.mark.parametrize("job", ["cli-macos", "mac-gui", "desktop-macos"])
def test_macos_legs_run_whatever_the_linux_legs_did(job: str) -> None:
    cond = job_if(job)
    # without a status function GitHub ANDs in success(), which a red Linux ancestor makes false
    assert cond.removeprefix("${{").lstrip().startswith("!cancelled()"), cond
    assert "needs.build-macos.result == 'success'" in cond
    for need in job_needs(job):
        assert f"needs.{need}.result == 'success'" in cond, f"{job}: if: does not check {need}"
    # the existing conditions stay
    assert "!inputs.smoke" in cond
    assert "inputs.macos != 'skip'" in cond


def test_smoke_macos_still_waits_for_the_linux_legs() -> None:
    assert "needs.desktop-linux.result" in job_if("smoke-macos")


def test_mac_gui_failure_evidence_step_is_last() -> None:
    body = job_text("mac-gui")
    names = list(re.finditer(r"^      - name: (.*)$", body, re.MULTILINE))
    last = names[-1]
    assert last.group(1).startswith("Failure evidence")
    step = body[last.start() :]
    assert re.search(r"^        if: failure\(\)", step, re.MULTILINE)
    assert "gui-prove.txt" in body and "gui-xcresult-summary.txt" in body


def test_mac_gui_xcodebuild_step_ends_with_the_failed_tests() -> None:
    body = job_text("mac-gui")
    start = body.index("      - name: Run the Gherkin features in Star.app (XCUITest)")
    step = body[start : body.index("      - name: ", start + 1)]
    trap = (
        """trap 'rc=$?; if [ "$rc" != 0 ]; then gherkin/summarize-xctest-failures.sh gherkin-gui.log || true; fi; """
        """exit "$rc"' EXIT"""
    )
    assert trap in step
    assert step.index(trap) < step.index("run_xcodebuild gherkin-gui.log")


def mac_gui_step(name: str) -> str:
    body = job_text("mac-gui")
    start = body.index(f"      - name: {name}")
    end = body.find("      - name: ", start + 1)
    return body[start:] if end < 0 else body[start:end]


def run_mac_gui_evidence(tmp_path: Path, log: str | None) -> list[str]:
    """Run the evidence step's shell block as the runner would, in a scratch checkout: its output lines."""
    block = mac_gui_step("Failure evidence").split("        run: |\n", 1)[1]
    lines: list[str] = []
    for line in block.splitlines():
        if line.strip() and not line.startswith("          "):
            break
        lines.append(line[10:])
    script = "\n".join(lines).replace("${{ matrix.shard.name }}", "ui")
    assert "${{" not in script
    (tmp_path / "gherkin").symlink_to(REPO / "gherkin")
    if log is not None:
        (tmp_path / "gherkin-gui.log").write_text(log)
    env = {**os.environ, "RUNNER_TEMP": str(tmp_path), "HOME": str(tmp_path)}
    env.pop("GITHUB_STEP_SUMMARY", None)
    # what the earlier steps of a red run leave behind: the prove script's real output, and an xcresult summary
    prove = subprocess.run(
        ["/bin/bash", "gherkin/prove-xctest-features.sh", "gui", "gherkin-gui.log", "uiA"],
        cwd=tmp_path, env=env, capture_output=True, text=True, timeout=60, check=False,
    )
    assert prove.stdout.startswith("::error::")
    (tmp_path / "gui-prove.txt").write_text(prove.stdout)
    (tmp_path / "gui-xcresult-summary.txt").write_text("  ::error file=a.swift::indented\n##[error]legacy\n")
    # `shell: bash` on a runner
    done = subprocess.run(
        ["/bin/bash", "-eo", "pipefail", "-c", script],
        cwd=tmp_path, env=env, capture_output=True, text=True, timeout=60, check=False,
    )
    assert done.returncode == 0, done.stderr
    return done.stdout.splitlines()


def error_commands(lines: list[str]) -> list[str]:
    """The lines a runner would turn into an error annotation: `::error` after any indent, `##[error]` anywhere."""
    return [line for line in lines if line.lstrip().startswith("::error") or "##[error]" in line]


def test_mac_gui_evidence_ends_with_one_error_naming_the_failed_tests(tmp_path: Path) -> None:
    test = "-[starUITests.GeneratedFeatureUITests testUiA]"
    log = (
        f"Test Case '{test}' started.\n"
        f"/p/GuiFeatureRunner.swift:1: error: {test} : failed: boom\n"
        f"Test Case '{test}' failed (1.0 seconds).\n"
        "** TEST FAILED **\n"
    )
    lines = run_mac_gui_evidence(tmp_path, log)
    assert error_commands(lines) == [lines[-1]]
    assert lines[-1].startswith("::error::")
    # the replayed evidence is still there, only no longer a command
    assert any(line.startswith("error: uiA: did not run") for line in lines)
    assert lines[-1].endswith("FAILED UI TESTS (1): testUiA")
    assert "testUiA: GuiFeatureRunner.swift:1: failed: boom" in lines[:-1]
    assert "FAILED UI TESTS (1): testUiA" in lines[:-1]


def test_mac_gui_evidence_without_a_log_says_so(tmp_path: Path) -> None:
    lines = run_mac_gui_evidence(tmp_path, None)
    assert error_commands(lines) == [lines[-1]]
    assert lines[-1].startswith("::error::")
    assert "NO LOG" in lines[-1]


def test_mac_gui_xcresult_summary_lines_are_cut() -> None:
    assert "cut -c1-400" in mac_gui_step("Print the xcresult failure summary")


def test_desktop_linux_failure_evidence_step_is_last():
    body = job_text("desktop-linux")
    names = re.findall(r"^      - name: (.+)$", body, re.MULTILINE)
    assert names[-1].startswith("Failure evidence")
    step = body[body.index("      - name: Failure evidence") :]
    assert "if: failure() || cancelled()" in step
    assert "continue-on-error: true" in step
    assert "actions: read" in body
    smoke = (WORKFLOW.parent / "gherkin-smoke.yml").read_text()
    callers = re.findall(r"^    permissions:\n((?:      .+\n)+)    uses: \./\.github/workflows/gherkin\.yml", smoke, re.MULTILINE)
    assert len(callers) == 2
    for perms in callers:
        assert "actions: read" in perms


@pytest.mark.parametrize(("job", "extra"), [("cli-linux", []), ("desktop-linux", ["gdb"])])
def test_linux_apt_step_uses_the_retry_script(job: str, extra: list[str]) -> None:
    body = job_text(job)
    start = body.index("      - name: Install apt prerequisites\n")
    step = body[start : body.index("      - name: ", start + 1)]
    words = step.split("run: |", 1)[1].replace("\\\n", " ").split()
    assert words == ["scripts/ci/apt-install-retry.sh", *APT_PACKAGES, *extra]
    assert "apt-get " not in body.replace("sudo apt-get clean", "")


def run_apt_script(tmp_path: Path, failures: int, *packages: str) -> tuple[int, list[str], list[str]]:
    """Run the real script with a fake sudo, whose first `failures` calls fail, and a fake sleep: (exit, sudo calls, sleeps)."""
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    sudo_log, sleep_log = tmp_path / "sudo.log", tmp_path / "sleep.log"
    fakes = {
        "sudo": f'echo "$*" >> "{sudo_log}"\n[ "$(grep -c . "{sudo_log}")" -gt {failures} ]\n',
        "sleep": f'echo "$*" >> "{sleep_log}"\n',
    }
    for name, script in fakes.items():
        path = bin_dir / name
        path.write_text("#!/bin/sh\n" + script)
        path.chmod(0o755)
    env = {**os.environ, "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}"}
    done = subprocess.run([str(APT_SCRIPT), *packages], env=env, capture_output=True, text=True, timeout=60, check=False)

    def lines(log: Path) -> list[str]:
        return log.read_text().splitlines() if log.exists() else []

    return done.returncode, lines(sudo_log), lines(sleep_log)


def test_apt_retry_succeeds_first_time(tmp_path: Path) -> None:
    rc, calls, sleeps = run_apt_script(tmp_path, 0, "libeigen3-dev", "gdb")
    assert rc == 0
    assert calls == [
        f"apt-get {APT_OPTS} update",
        f"apt-get {APT_OPTS} install -y --no-install-recommends libeigen3-dev gdb",
    ]
    assert sleeps == []


def test_apt_retry_recovers_after_two_failures(tmp_path: Path) -> None:
    # one failed `update` ends an attempt, so two failed calls are two failed attempts
    rc, calls, sleeps = run_apt_script(tmp_path, 2, "gdb")
    assert rc == 0
    assert [c.split()[7] for c in calls] == ["update", "update", "update", "install"]
    assert sleeps == ["30", "60"]


def test_apt_retry_gives_up_after_five_attempts(tmp_path: Path) -> None:
    rc, calls, sleeps = run_apt_script(tmp_path, 1000, "gdb")
    assert rc == 1
    assert calls == [f"apt-get {APT_OPTS} update"] * 5
    assert sleeps == ["30", "60", "120", "180"]


def test_apt_retry_without_packages_never_runs_apt(tmp_path: Path) -> None:
    rc, calls, sleeps = run_apt_script(tmp_path, 0)
    assert rc != 0
    assert calls == [] and sleeps == []
