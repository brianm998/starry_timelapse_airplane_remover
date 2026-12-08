"""gui-prepare.sh (the build prep shared by build-gui and test-gui) and how build-gui calls it."""

import shutil
import subprocess
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / ".mason" / "scripts"
VIDEO = "gui/videos/11_30_2024-fx3-aurora-topaz-star.mp4"


def _checkout(tmp_path: Path) -> Path:
    scripts = tmp_path / ".mason" / "scripts"
    scripts.mkdir(parents=True)
    shutil.copy(SCRIPTS / "gui-prepare.sh", scripts / "gui-prepare.sh")
    for name in ("link-artifacts.sh", "ensure-decision-trees-debug.sh"):
        stub = scripts / name
        stub.write_text(f'#!/bin/bash\necho {name} >> "{tmp_path}/ran"\n')
        stub.chmod(0o755)
    # gui-prepare.sh calls this on a GitHub runner (the user there is `runner`), so the fake checkout needs it.
    ci = tmp_path / "scripts" / "ci"
    ci.mkdir(parents=True)
    strip = ci / "strip-app-icon.sh"
    strip.write_text(f'#!/bin/bash\necho strip-app-icon.sh >> "{tmp_path}/ran"\n')
    strip.chmod(0o755)
    return tmp_path


def _run(checkout: Path) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [str(checkout / ".mason/scripts/gui-prepare.sh")], capture_output=True, text=True, check=True
    )


def _touch(checkout: Path, rel: str) -> None:
    p = checkout / rel
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text("")


def test_missing_files_are_excluded(tmp_path: Path) -> None:
    co = _checkout(tmp_path)
    out = _run(co)
    assert (co / "ran").read_text().split() == ["link-artifacts.sh", "ensure-decision-trees-debug.sh"]
    assert out.stdout.strip() == (
        "EXCLUDED_SOURCE_FILE_NAMES=11_30_2024-fx3-aurora-topaz-star.mp4 ffmpeg ffprobe"
    )


def test_nothing_printed_when_all_present(tmp_path: Path) -> None:
    co = _checkout(tmp_path)
    for rel in (VIDEO, "external_binaries/bin/ffmpeg", "external_binaries/bin/ffprobe"):
        _touch(co, rel)
    assert _run(co).stdout == ""


def test_only_missing_ones_named(tmp_path: Path) -> None:
    co = _checkout(tmp_path)
    _touch(co, VIDEO)
    _touch(co, "external_binaries/bin/ffmpeg")
    assert _run(co).stdout.strip() == "EXCLUDED_SOURCE_FILE_NAMES=ffprobe"


def test_build_gui_prepares_before_xcodebuild() -> None:
    toml = tomllib.loads((ROOT / ".mason" / "mason.toml").read_text())
    assert "build-gui.sh" in toml["suite"]["build-gui"]["command"]
    script = (SCRIPTS / "build-gui.sh").read_text()
    assert script.index("gui-prepare.sh") < script.index("xcodebuild-signed.sh")
    assert "gui-prepare.sh" in (SCRIPTS / "gui-tests.sh").read_text()
