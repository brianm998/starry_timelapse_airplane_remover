import datetime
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


TODAY = datetime.date(2026, 12, 5)


def run(q):
    errors, warnings, _ = cq.check(q, GEN, TODAY)
    return errors, warnings


def day(n, **kw):
    """(errors, expired) of one entry dated 2026-12-01, `n` days later."""
    since = datetime.date(2026, 12, 1)
    q = {"desktop": {"uiMultiChoiceOtherFrames": entry(since=since.isoformat(), **kw)}}
    errors, _, expired = cq.check(q, GEN, since + datetime.timedelta(days=n))
    return errors, expired


def test_committed_file_is_valid():
    # real today: expiry is a separate list, so the calendar cannot fail this test
    with open(os.path.join(HERE, "..", "quarantine.json")) as fh:
        errors, _, _ = cq.check(json.load(fh), GEN, datetime.datetime.now(datetime.timezone.utc).date())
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
    assert cq.main(["x", str(q), GEN, "--today", "2026-12-05"]) == 0
    assert capsys.readouterr().out.startswith("::warning::")


def test_ticket_needed_passes_on_day_7_and_fails_on_day_8():
    assert day(7, ticket="needed") == ([], [])
    errors, expired = day(8, ticket="needed")
    assert errors == [] and len(expired) == 1 and "no ticket after 8 days" in expired[0]


def test_ticketed_entry_passes_on_day_30_and_fails_on_day_31():
    assert day(30) == ([], [])
    errors, expired = day(31)
    assert errors == [] and len(expired) == 1 and "31 days without renewal" in expired[0]


def test_renewal_restarts_the_30_days():
    # renewed on day 20: passes on day 50, fails on day 51
    assert day(50, renewed="2026-12-21") == ([], [])
    assert len(day(51, renewed="2026-12-21")[1]) == 1


def test_renewal_does_not_excuse_a_missing_ticket():
    errors, expired = day(8, ticket="needed", renewed="2026-12-08")
    assert errors == [] and len(expired) == 1 and "no ticket" in expired[0]


def test_bad_dates_rejected():
    for key in ("since", "renewed"):
        for bad in ("soon", "20261201", "2026-13-01", 5, None, "2026-12-06"):  # the last is after TODAY
            errors, _ = run({"desktop": {"uiMultiChoiceOtherFrames": entry(**{key: bad})}})
            assert any(key in x for x in errors), (key, bad)


def test_main_fails_on_expiry_only_when_asked(tmp_path, capsys):
    q = tmp_path / "q.json"
    q.write_text(json.dumps({"desktop": {"uiMultiChoiceOtherFrames": entry(ticket="needed")}}))
    args = ["x", str(q), GEN, "--today", "2026-12-09"]
    assert cq.main(args) == 0
    assert "::error::" not in capsys.readouterr().out
    assert cq.main(args + ["--fail-expired"]) == 1
    assert "::error::gherkin/quarantine.json: desktop/uiMultiChoiceOtherFrames: no ticket" in capsys.readouterr().out
