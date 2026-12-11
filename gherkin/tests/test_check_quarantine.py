import importlib.util
import json
import os

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("check_quarantine", os.path.join(HERE, "..", "check-quarantine.py"))
cq = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cq)

GEN = os.path.join(HERE, "..", "generated")


def entry(**kw):
    e = {"kind": "product", "reason": "step X saw 3", "ticket": 12, "since": "2026-12-01"}
    e.update(kw)
    return e


def run(q):
    return cq.check(q, GEN)


def test_committed_file_is_valid():
    with open(os.path.join(HERE, "..", "quarantine.json")) as fh:
        errors, _ = run(json.load(fh))
    assert errors == []


def test_valid_entry_passes():
    errors, warnings = run({"desktop": {"uiMultiChoiceOtherFrames": entry(os=["linux"])}})
    assert errors == [] and warnings == []


def test_unknown_feature_rejected():
    errors, _ = run({"desktop": {"uiNoSuchFeature": entry()}})
    assert any("not a feature" in e for e in errors)


def test_missing_reason_rejected():
    e = entry()
    del e["reason"]
    errors, _ = run({"desktop": {"uiMultiChoiceOtherFrames": e}})
    assert any("reason" in x for x in errors)


def test_bad_ticket_rejected():
    for bad in (0, -3, "12", "soon", None, True, 1.5):
        errors, _ = run({"desktop": {"uiMultiChoiceOtherFrames": entry(ticket=bad)}})
        assert any("ticket" in x for x in errors), bad


def test_bad_os_rejected():
    for bad in (["freebsd"], [], "linux", ["linux", "ios"]):
        errors, _ = run({"desktop": {"uiMultiChoiceOtherFrames": entry(os=bad)}})
        assert any("os must" in x for x in errors), bad


def test_needed_warns_but_passes():
    errors, warnings = run({"mac-gui": {"uiPainterOpens": entry(ticket="needed")}})
    assert errors == []
    assert len(warnings) == 1 and "uiPainterOpens" in warnings[0]


def test_main_prints_warning_annotation(tmp_path, capsys):
    q = tmp_path / "q.json"
    q.write_text(json.dumps({"mac-gui": {"uiPainterOpens": entry(ticket="needed")}, "cli": {}}))
    assert cq.main(["x", str(q), GEN]) == 0
    assert capsys.readouterr().out.startswith("::warning::")
