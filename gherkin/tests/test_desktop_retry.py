"""run-desktop-features.sh re-runs a failed feature only after a hang, and summarize-desktop-features.sh reports it.

A stub gradlew counts its runs per feature and fails the first run (or every run) in the way $STUB_MODE names."""
import os
import shutil
import stat
import subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
GHERKIN = os.path.join(HERE, "..")

STUB = """#!/usr/bin/env bash
# $STUB_MODE is "feature=mode ..."; a mode fails the first run of the feature, "<mode>!" every run.
for a in "$@"; do case "$a" in *GeneratedFeatureTests.*) f=${a##*.}; f=${f%Feature};; esac; done
mkdir -p build/test-results/gherkinTest build/gherkin-each
n=$(cat "build/count-$f" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "build/count-$f"
mode=""
for kv in $STUB_MODE; do [ "${kv%%=*}" = "$f" ] && mode=${kv#*=}; done
always=0; case "$mode" in *!) always=1; mode=${mode%!};; esac
if [ -n "$mode" ] && { [ "$always" = 1 ] || [ "$n" = 1 ]; }; then
  case "$mode" in
    assert)   echo '<testsuite tests="1" skipped="0" failures="1"><failure message="expected 3"/></testsuite>' > build/test-results/gherkinTest/x.xml; exit 1 ;;
    watchdog) echo '::group::stard hang watchdog: dump 1' >> build/gherkin-each/hang-watchdog.log
              echo '<testsuite tests="1" skipped="0" failures="1"><failure message="x"/></testsuite>' > build/test-results/gherkinTest/x.xml; exit 1 ;;
    wedge)    echo '<testsuite tests="1" skipped="0" failures="1"><failure message="x"/><system-out>RENDER WEDGE: frame</system-out></testsuite>' > build/test-results/gherkinTest/x.xml; exit 1 ;;
    stephung) echo '<testsuite tests="1" skipped="0" failures="1"><failure message="x"/><system-out>STEP HUNG: step 4</system-out></testsuite>' > build/test-results/gherkinTest/x.xml; exit 1 ;;
    limit)    sleep 30 ;;
  esac
fi
echo '<testsuite tests="1" skipped="0" failures="0"/>' > build/test-results/gherkinTest/x.xml
"""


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


def run(root, stub, script, args, mode="", extra=None):
    env = dict(os.environ, STUB_MODE=mode, STAR_GHERKIN_GRADLEW=str(stub))
    for k in ("GITHUB_STEP_SUMMARY", "STAR_FEATURE_TIMEOUT_SECONDS", "STAR_HANG_WATCHDOG_SECONDS", "STAR_GHERKIN_QUARANTINE"):
        env.pop(k, None)
    env.update(extra or {})
    return subprocess.run(["bash", str(root / "gherkin" / script), *args], env=env, capture_output=True, text=True, timeout=120)


def runs(root, f):
    return int((root / "star-desktop" / "build" / f"count-{f}").read_text())


def each(root, f):
    return root / "star-desktop" / "build" / "gherkin-each" / f


def test_each_hang_signal_is_retried_and_counted(tmp_path):
    cases = {"watchdog": "stard watchdog", "wedge": "RENDER WEDGE", "stephung": "STEP HUNG", "limit": "time limit"}
    for mode, kind in cases.items():
        root, stub = tree(tmp_path / mode)
        extra = {"STAR_FEATURE_TIMEOUT_SECONDS": "1"} if mode == "limit" else None
        r = run(root, stub, "run-desktop-features.sh", ["stard", "h", "ok"], f"h={mode}", extra)
        assert r.returncode == 0, mode + r.stdout + r.stderr
        assert runs(root, "h") == 2, mode
        assert runs(root, "ok") == 1
        assert f"::warning::h: passed on retry after {kind}" in r.stdout, r.stdout
        assert (each(root, "h") / "PASSED").exists()
        assert (each(root, "h") / "PASSED_ON_RETRY").read_text().strip() == kind
        assert not (each(root, "ok") / "PASSED_ON_RETRY").exists()
        s = run(root, stub, "summarize-desktop-features.sh", ["h", "ok"])
        assert s.returncode == 0, s.stdout
        assert f"1 features passed on retry: h" in s.stdout
        assert "::notice::1 features passed on retry: h" in s.stdout


def test_assertion_failure_is_not_retried(tmp_path):
    root, stub = tree(tmp_path)
    r = run(root, stub, "run-desktop-features.sh", ["stard", "a", "ok"], "a=assert")
    assert r.returncode == 1, r.stdout
    assert runs(root, "a") == 1
    assert "::error::1 of the features failed: a" in r.stdout
    assert not (each(root, "a") / "PASSED_ON_RETRY").exists()


def test_a_hang_that_hangs_again_fails_after_one_retry(tmp_path):
    root, stub = tree(tmp_path)
    r = run(root, stub, "run-desktop-features.sh", ["stard", "h"], "h=wedge!")
    assert r.returncode == 1, r.stdout
    assert runs(root, "h") == 2
    assert "passed on retry" not in r.stdout


def test_hung_quarantined_feature_is_retried_then_report_only(tmp_path):
    root, stub = tree(tmp_path)
    q = {"STAR_GHERKIN_QUARANTINE": "h|77|flaky"}
    r = run(root, stub, "run-desktop-features.sh", ["stard", "h"], "h=wedge!", q)
    assert r.returncode == 0, r.stdout
    assert runs(root, "h") == 2
    assert "::warning::h: failed (quarantined: flaky, ticket 77)" in r.stdout
