"""prove-xctest-features.sh gui on fixture xcodebuild logs, with a quarantine set."""
import os
import subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "..", "prove-xctest-features.sh")
QUAR = "uiB|needed|band did not take\n"


def log(results, failures):
    lines = []
    for name, res in results.items():
        t = "test" + name[0].upper() + name[1:] + "Feature"
        lines.append(f"Test Case '-[starUITests.GeneratedFeatureTests {t}]' started.")
        lines.append(f"Test Case '-[starUITests.GeneratedFeatureTests {t}]' {res} (1.0 seconds).")
    n = len(results)
    lines.append(f"\t Executed {n} tests, with {failures} failure{'' if failures == 1 else 's'} (0 unexpected) in 3.0 (3.0) seconds")
    return "\n".join(lines) + "\n"


def prove(tmp_path, text, features, quarantine=QUAR):
    p = tmp_path / "gui.log"
    p.write_text(text)
    env = dict(os.environ, STAR_GHERKIN_QUARANTINE=quarantine)
    env.pop("GITHUB_STEP_SUMMARY", None)
    return subprocess.run(["bash", SCRIPT, "gui", str(p), *features], env=env, capture_output=True, text=True)


def test_quarantined_failure_accepted(tmp_path):
    r = prove(tmp_path, log({"uiA": "passed", "uiB": "failed", "uiC": "passed"}, 1), ["uiA", "uiB", "uiC"])
    assert r.returncode == 0, r.stdout
    assert "::warning::uiB: failed (quarantined: band did not take, ticket needed)" in r.stdout


def test_unquarantined_failure_rejected(tmp_path):
    r = prove(tmp_path, log({"uiA": "passed", "uiB": "passed", "uiC": "failed"}, 1), ["uiA", "uiB", "uiC"])
    assert r.returncode == 1
    assert "::error::uiC: failed" in r.stdout


def test_one_failure_without_quarantine_rejected(tmp_path):
    r = prove(tmp_path, log({"uiA": "passed", "uiB": "failed", "uiC": "passed"}, 1), ["uiA", "uiB", "uiC"], quarantine="")
    assert r.returncode == 1


def test_extra_failure_beyond_quarantined_rejected(tmp_path):
    # quarantined uiB failed, and the log counts two failures: the second is unaccounted for
    r = prove(tmp_path, log({"uiA": "passed", "uiB": "failed", "uiC": "passed"}, 2), ["uiA", "uiB", "uiC"])
    assert r.returncode == 1


def test_quarantined_that_did_not_run_rejected(tmp_path):
    text = log({"uiA": "passed", "uiC": "passed"}, 0).replace("Executed 2", "Executed 3")
    r = prove(tmp_path, text, ["uiA", "uiB", "uiC"])
    assert r.returncode == 1


def test_all_green_still_passes(tmp_path):
    r = prove(tmp_path, log({"uiA": "passed", "uiB": "passed", "uiC": "passed"}, 0), ["uiA", "uiB", "uiC"])
    assert r.returncode == 0
