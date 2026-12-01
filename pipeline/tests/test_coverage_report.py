"""scripts/ci/coverage_report.py and the rules scripts/ci/coverage.sh must keep (task #1520).

The summariser is run as coverage.sh runs it, a subprocess, on made-up reports in a made-up checkout.
"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path
from typing import Any

import pytest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "ci" / "coverage_report.py"
SHELL = ROOT / "scripts" / "ci" / "coverage.sh"


def run(*args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, "-I", str(SCRIPT), *args], check=False, capture_output=True, text=True
    )


def write(root: Path, rel: str, text: str = "") -> Path:
    path = root / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    return path


def record(path: Path | str, *hits: int) -> str:
    lines = "".join(f"DA:{n},{h}\n" for n, h in enumerate(hits, 1))
    return f"SF:{path}\n{lines}end_of_record\n"


def convert(root: Path, target: str, flag: str, report: Path) -> subprocess.CompletedProcess[str]:
    out = root / "out"
    return run("convert", "--target", target, "--root", str(root), "--out", str(out), flag, str(report))


def load(root: Path, target: str) -> Any:
    return json.loads((root / "out" / f"{target}.json").read_text())


def test_lcov_keeps_own_sources_and_totals_them(tmp_path: Path) -> None:
    own = [write(tmp_path, f"daemon/Sources/stard/{n}.swift") for n in ("A", "B", "Unused")]
    generated = write(tmp_path, "daemon/Sources/StarDaemonMessages/star.pb.swift")
    other = write(tmp_path, "StarCore/Sources/StarCore/Config.swift")
    test = write(tmp_path, "daemon/Tests/StarDaemonTests/ATests.swift")
    report = write(
        tmp_path,
        "raw.lcov",
        record(own[0], 1, 0, 0, 0)
        + record(own[1], 5, 5)
        + record(generated, 1)
        + record(other, 1)
        + record(test, 1)
        + record("/usr/include/elsewhere.swift", 1),
    )
    assert convert(tmp_path, "daemon", "--lcov", report).returncode == 0
    result = load(tmp_path, "daemon")
    assert result["totals"] == {"files": 2, "lines": 6, "covered": 3, "percent": 50.0}
    assert [f["path"] for f in result["files"]] == [
        "daemon/Sources/stard/A.swift",
        "daemon/Sources/stard/B.swift",
    ]
    assert result["unmeasured"] == ["daemon/Sources/stard/Unused.swift"]
    lcov = (tmp_path / "out" / "daemon.lcov").read_text()
    assert "SF:daemon/Sources/stard/A.swift\nDA:1,1\nDA:2,0\n" in lcov
    assert "LF:4\nLH:1\n" in lcov
    assert "pb.swift" not in lcov and "StarCore" not in lcov


def test_lcov_resolves_symlinks_and_merges_repeated_records(tmp_path: Path) -> None:
    root = tmp_path / "checkout"
    source = write(root, "gui/star/View.swift")
    link = tmp_path / "link"
    link.symlink_to(root)
    report = write(
        tmp_path, "raw.lcov", record(source, 1, 0, 0) + record(link / "gui/star/View.swift", 0, 1, 0)
    )
    assert convert(root, "gui", "--lcov", report).returncode == 0
    assert load(root, "gui")["totals"] == {"files": 1, "lines": 3, "covered": 2, "percent": 66.7}


def test_jacoco_maps_packages_to_files_and_counts_covered_instructions(tmp_path: Path) -> None:
    main = "star-desktop/src/main/kotlin"
    write(tmp_path, f"{main}/com/star/desktop/Main.kt", "package com.star.desktop\n")
    # A directory that does not follow the package.
    write(tmp_path, f"{main}/odd/Widget.kt", "// header\npackage com.star.desktop.ui\n")
    report = write(
        tmp_path,
        "jacoco.xml",
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<!DOCTYPE report PUBLIC "-//JACOCO//DTD Report 1.1//EN" "report.dtd"><report name="x">'
        '<package name="com/star/desktop"><sourcefile name="Main.kt">'
        '<line nr="3" mi="4" ci="0"/><line nr="4" mi="2" ci="1"/></sourcefile></package>'
        '<package name="com/star/desktop/ui"><sourcefile name="Widget.kt">'
        '<line nr="9" mi="0" ci="7"/></sourcefile></package>'
        '<package name="com/star/proto"><sourcefile name="Star.java">'
        '<line nr="1" mi="0" ci="1"/></sourcefile></package></report>',
    )
    assert convert(tmp_path, "desktop", "--jacoco", report).returncode == 0
    result = load(tmp_path, "desktop")
    assert result["totals"] == {"files": 2, "lines": 3, "covered": 2, "percent": 66.7}
    assert [f["path"] for f in result["files"]] == [
        f"{main}/com/star/desktop/Main.kt",
        f"{main}/odd/Widget.kt",
    ]


@pytest.mark.parametrize("hits", [None, (0, 0)], ids=["no own file", "nothing covered"])
def test_an_empty_result_is_an_error_and_removes_old_numbers(
    tmp_path: Path, hits: tuple[int, ...] | None
) -> None:
    source = write(tmp_path, "cli/Sources/star/StarCli.swift")
    good = write(tmp_path, "good.lcov", record(source, 1))
    assert convert(tmp_path, "cli", "--lcov", good).returncode == 0
    bad = write(tmp_path, "bad.lcov", record(source, *hits) if hits else record("/elsewhere.swift", 1))
    result = convert(tmp_path, "cli", "--lcov", bad)
    assert result.returncode == 1
    assert "coverage: cli" in result.stderr
    assert not (tmp_path / "out" / "cli.json").exists()
    assert not (tmp_path / "out" / "cli.lcov").exists()


def test_summary_orders_by_uncovered_lines_and_marks_missing_targets(tmp_path: Path) -> None:
    few = write(tmp_path, "StarCore/Sources/StarCore/Few.swift")
    many = write(tmp_path, "StarCore/Sources/StarCore/Many.swift")
    full = write(tmp_path, "StarCore/Sources/StarCore/Full.swift")
    report = write(tmp_path, "raw.lcov", record(few, 1, 0) + record(many, 1, 0, 0, 0) + record(full, 1))
    assert convert(tmp_path, "starcore", "--lcov", report).returncode == 0
    assert run("summary", "--root", str(tmp_path), "--out", str(tmp_path / "out")).returncode == 0
    text = (tmp_path / "out" / "summary.md").read_text()
    assert "| starcore | unknown | 3 | 7 | 3 | 42.9% |" in text
    assert text.index("Many.swift | 3 |") < text.index("Few.swift | 1 |")
    assert "Full.swift |" not in text
    for target in ("cli", "daemon", "gui", "desktop"):
        assert f"| {target} | no result |" in text


def test_coverage_script_forces_the_cpu_merge_and_stays_off_the_display() -> None:
    script = SHELL.read_text()
    assert "export STAR_USE_GPU_FOR_MERGE=0\n" in script
    assert "starUITests" not in script
    assert "caffeinate" not in script
    assert ".mason/scripts/gui-tests.sh" in script
    assert "xcodebuild" not in script


def test_coverage_script_refuses_an_unknown_target(tmp_path: Path) -> None:
    command = ["bash", str(SHELL), "nonsense"]
    result = subprocess.run(command, check=False, capture_output=True, text=True, cwd=tmp_path)
    assert result.returncode == 64
    assert "unknown target nonsense" in result.stderr
