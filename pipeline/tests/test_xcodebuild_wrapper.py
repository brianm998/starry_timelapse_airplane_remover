"""xcodebuild-signed.sh supervision of a test run, against stubs."""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parents[2] / ".mason" / "scripts" / "xcodebuild-signed.sh"


def make(tmp_path: Path, body: str) -> tuple[Path, dict[str, str]]:
    scripts = tmp_path / ".mason" / "scripts"
    scripts.mkdir(parents=True)
    shutil.copy(SCRIPT, scripts / "xcodebuild-signed.sh")
    (scripts / "link-artifacts.sh").write_text("#!/bin/bash\nexit 0\n")
    (scripts / "ensure-decision-trees-debug.sh").write_text(f'#!/bin/bash\necho ensured >> "{tmp_path}/ensure.log"\n')
    bindir = tmp_path / "bin"
    bindir.mkdir()
    (bindir / "xcodebuild").write_text("#!/bin/bash\n" + body + "\n")
    (bindir / "xcodebuild").chmod(0o755)
    env = {k: v for k, v in os.environ.items() if not k.startswith("STAR_")}
    env["PATH"] = f"{bindir}:/usr/bin:/bin"
    env["STAR_XCODEBUILD_POLL_S"] = "1"
    env["STAR_XCODEBUILD_HANG_AFTER_S"] = "2"
    return scripts / "xcodebuild-signed.sh", env


def run(script: Path, env: dict[str, str], *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["/bin/bash", str(script), *args], check=False, env=env, capture_output=True, text=True, timeout=60
    )


@pytest.mark.parametrize("code", [0, 3])
def test_status_is_propagated(tmp_path: Path, code: int) -> None:
    script, env = make(tmp_path, f"exit {code}")
    assert run(script, env, "-scheme", "star", "test").returncode == code
    assert run(script, env, "-scheme", "star", "build").returncode == code


def test_idle_test_run_is_killed_as_hung(tmp_path: Path) -> None:
    script, env = make(tmp_path, "sleep 30")
    done = run(script, env, "-scheme", "star", "test")
    assert done.returncode == 75
    assert "HUNG: instruments server" in done.stderr
    assert "testmanagerd" in done.stderr and "Star.app" in done.stderr and "stray xcodebuild" in done.stderr


def test_non_test_action_is_not_supervised(tmp_path: Path) -> None:
    script, env = make(tmp_path, "sleep 4")
    assert run(script, env, "build").returncode == 0


def test_disabled_with_zero(tmp_path: Path) -> None:
    script, env = make(tmp_path, "sleep 4")
    env["STAR_XCODEBUILD_HANG_AFTER_S"] = "0"
    assert run(script, env, "test").returncode == 0


def _stale_bundle(root: Path) -> Path:
    b = root / "dd" / "Build" / "Products" / "Debug" / "Star.app" / "Contents" / "PlugIns" / "starTests.xctest"
    (b / "Contents" / "MacOS").mkdir(parents=True)
    return b


def test_unsigned_test_bundle_is_removed(tmp_path: Path) -> None:
    script, env = make(tmp_path, f"touch {tmp_path}/ran")
    bundle = _stale_bundle(tmp_path)
    done = run(script, env, "-derivedDataPath", str(tmp_path / "dd"), "build")
    assert done.returncode == 0
    assert not bundle.exists()
    assert (tmp_path / "ran").exists()
    assert "removing unsigned/invalid" in done.stderr


def test_nothing_deleted_without_derived_data_path(tmp_path: Path) -> None:
    script, env = make(tmp_path, "exit 0")
    bundle = _stale_bundle(tmp_path)
    done = run(script, env, "build")
    assert done.returncode == 0
    assert bundle.exists()


def test_busy_run_is_not_killed(tmp_path: Path) -> None:
    script, env = make(tmp_path, "end=$((SECONDS+12)); while [ $SECONDS -lt $end ]; do :; done")
    # Wider than make()'s window: bash's SECONDS and Linux cputime are whole seconds, so a 2 s window
    # can be checked after ~1 s of real time, when a busy shell still reads as 0 CPU seconds.
    env["STAR_XCODEBUILD_HANG_AFTER_S"] = "4"
    env["STAR_XCODEBUILD_HANG_CPU_S"] = "1"
    done = run(script, env, "test")
    assert done.returncode == 0, done.stderr
    assert "HUNG" not in done.stderr


GUI = ("-project", "gui/star.xcodeproj", "-scheme", "star", "build")


def make_echo(tmp_path: Path) -> tuple[Path, dict[str, str]]:
    return make(tmp_path, 'echo "ARGS: $*"')


def test_gui_build_ensures_trees_and_excludes_missing_media(tmp_path: Path) -> None:
    script, env = make_echo(tmp_path)
    done = run(script, env, *GUI)
    assert done.returncode == 0
    assert (tmp_path / "ensure.log").exists()
    assert "EXCLUDED_SOURCE_FILE_NAMES=11_30_2024-fx3-aurora-topaz-star.mp4 ffmpeg ffprobe" in done.stdout


def test_gui_build_keeps_present_media(tmp_path: Path) -> None:
    script, env = make_echo(tmp_path)
    for rel in ("gui/videos/11_30_2024-fx3-aurora-topaz-star.mp4", "external_binaries/bin/ffmpeg", "external_binaries/bin/ffprobe"):
        f = tmp_path / rel
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text("x")
    done = run(script, env, *GUI)
    assert done.returncode == 0
    assert (tmp_path / "ensure.log").exists()
    assert "EXCLUDED_SOURCE_FILE_NAMES" not in done.stdout


def test_non_gui_build_is_unchanged(tmp_path: Path) -> None:
    script, env = make_echo(tmp_path)
    done = run(script, env, "-scheme", "star", "build")
    assert done.returncode == 0
    assert not (tmp_path / "ensure.log").exists()
    assert "EXCLUDED_SOURCE_FILE_NAMES" not in done.stdout
