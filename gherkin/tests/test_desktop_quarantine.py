"""run-desktop-features.sh and summarize-desktop-features.sh with a quarantine set, over a temp copy of the tree and a stub gradlew."""
import os
import shutil
import stat
import subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
GHERKIN = os.path.join(HERE, "..")

STUB = """#!/usr/bin/env bash
# stand-in for ./gradlew: fails the features named in $STUB_FAIL, otherwise writes a passing one-test XML
for a in "$@"; do case "$a" in *GeneratedFeatureTests.*) f=${a##*.}; f=${f%Feature};; esac; done
mkdir -p build/test-results/gherkinTest
case " $STUB_FAIL " in
  *" $f "*) echo "stub: $f fails"; exit 1 ;;
esac
echo '<testsuite tests="1" skipped="0" failures="0"/>' > build/test-results/gherkinTest/x.xml
"""

QUAR = "uiA|needed|step saw 16\nuiB|77|other | with a bar\n"


def tree(tmp):
    root = tmp / "repo"
    (root / "gherkin").mkdir(parents=True)
    (root / "star-desktop").mkdir()
    for s in ("run-desktop-features.sh", "summarize-desktop-features.sh", "hang-watchdog.sh"):
        shutil.copy(os.path.join(GHERKIN, s), root / "gherkin" / s)
    stub = root / "gradlew-stub"
    stub.write_text(STUB)
    stub.chmod(stub.stat().st_mode | stat.S_IEXEC)
    return root, stub


def run(root, stub, script, args, fail, quarantine):
    env = dict(os.environ, STUB_FAIL=fail, STAR_GHERKIN_QUARANTINE=quarantine, STAR_GHERKIN_GRADLEW=str(stub))
    env.pop("GITHUB_STEP_SUMMARY", None)
    env.pop("STAR_FEATURE_TIMEOUT_SECONDS", None)
    env.pop("STAR_HANG_WATCHDOG_SECONDS", None)
    return subprocess.run(["bash", str(root / "gherkin" / script), *args], env=env, capture_output=True, text=True, timeout=120)


def test_quarantined_failure_exits_0(tmp_path):
    root, stub = tree(tmp_path)
    r = run(root, stub, "run-desktop-features.sh", ["stard", "uiA", "uiB", "uiC"], "uiA uiB", QUAR)
    assert r.returncode == 0, r.stdout + r.stderr
    assert "::warning::uiA: failed (quarantined: step saw 16, ticket needed)" in r.stdout
    assert "::warning::uiB: failed (quarantined: other | with a bar, ticket 77)" in r.stdout
    assert "== uiC: passed" in r.stdout
    s = run(root, stub, "summarize-desktop-features.sh", ["uiA", "uiB", "uiC"], "", QUAR)
    assert s.returncode == 0, s.stdout
    assert "::error::" not in s.stdout


def test_other_failure_still_exits_1(tmp_path):
    root, stub = tree(tmp_path)
    r = run(root, stub, "run-desktop-features.sh", ["stard", "uiA", "uiC"], "uiA uiC", QUAR)
    assert r.returncode == 1, r.stdout
    assert "::error::1 of the features failed: uiC" in r.stdout
    s = run(root, stub, "summarize-desktop-features.sh", ["uiA", "uiC"], "", QUAR)
    assert s.returncode == 1
    assert "::error::uiC: no PASSED marker" in s.stdout


def test_without_quarantine_a_failure_exits_1(tmp_path):
    root, stub = tree(tmp_path)
    r = run(root, stub, "run-desktop-features.sh", ["stard", "uiA", "uiC"], "uiA", "")
    assert r.returncode == 1


def test_quarantined_pass_is_noticed_and_marked(tmp_path):
    root, stub = tree(tmp_path)
    r = run(root, stub, "run-desktop-features.sh", ["stard", "uiA", "uiC"], "", QUAR)
    assert r.returncode == 0
    assert "::notice::uiA: quarantined but passed" in r.stdout
    assert (root / "star-desktop/build/gherkin-each/uiA/PASSED").exists()


def test_summary_row_for_quarantined(tmp_path):
    root, stub = tree(tmp_path)
    run(root, stub, "run-desktop-features.sh", ["stard", "uiA", "uiC"], "uiA", QUAR)
    summary = tmp_path / "summary.md"
    env = dict(os.environ, STAR_GHERKIN_QUARANTINE=QUAR, GITHUB_STEP_SUMMARY=str(summary))
    s = subprocess.run(["bash", str(root / "gherkin/summarize-desktop-features.sh"), "uiA", "uiC"], env=env, capture_output=True, text=True)
    assert s.returncode == 0
    text = summary.read_text()
    assert "| uiA | ⚠ failed (quarantined, no ticket yet) |" in text
    assert "| uiC | ✅ passed |" in text


def test_windows_quarantine_step_after_setup_swift():
    """gha-setup-swift re-exports env as single-line GITHUB_ENV entries and rejects a multi-line STAR_GHERKIN_QUARANTINE."""
    text = open(os.path.join(GHERKIN, "..", ".github", "workflows", "gherkin.yml")).read()
    start = text.index("\n  desktop-windows:")
    nxt = text.find("\n  desktop-", start + 1)
    job = text[start:nxt if nxt > 0 else len(text)]
    assert "- name: Quarantine set" in job and "compnerd/gha-setup-swift" in job
    assert job.index("- name: Quarantine set") > job.index("compnerd/gha-setup-swift")
