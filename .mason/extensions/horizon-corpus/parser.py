# SPDX-License-Identifier: GPL-3.0-or-later
"""MASON `parser:horizon-corpus`: corpus-eval's results.json judged against horizon_corpus/baseline.json.

The suite prints `HORIZON-CORPUS-RESULTS <absolute path of results.json>` followed by the one-line records
`HORIZON-CORPUS-RESULTS-JSON <json>` and `HORIZON-CORPUS-BASELINE-JSON <json>`; when they are present they are
judged and no file is read (the suite may have run on a node). Without them the path is read, as before. MASON starts this program in the
approved copy of this folder with no `MASON_*` variables, so the baseline is the one in the first ancestor of
the results file that holds `horizon_corpus/baseline.json`. A suite that cannot run prints
`HORIZON-CORPUS-ERROR <why>` instead. Contract: docs/stages/s1424.md and docs/stages/s1425.md.
"""

from __future__ import annotations

import json
import math
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import cast

NAME = "horizon-corpus"
VERSION = "1.3.0"
PROVIDES = ["parser:horizon-corpus"]
SCHEMA = 1
BASELINE = Path("horizon_corpus") / "baseline.json"
RESULTS_LINE = re.compile(r"^HORIZON-CORPUS-RESULTS (.+)$")
RESULTS_JSON_LINE = re.compile(r"^HORIZON-CORPUS-RESULTS-JSON (.+)$")
BASELINE_JSON_LINE = re.compile(r"^HORIZON-CORPUS-BASELINE-JSON (.+)$")
ERROR_LINE = re.compile(r"^HORIZON-CORPUS-ERROR (.+)$")
# Float noise: a change of exactly the tolerance passes.
EPSILON = 1e-9

# How a rise in each of corpus-eval's metrics counts (CorpusScoring.swift): +1 worse, -1 better.
# signed_mean_pct is judged by its distance from zero.
DIRECTIONS = {
    "mean_error_pct": 1,
    "p95_error_pct": 1,
    "columns_off_pct": 1,
    "signed_mean_pct": 1,
    "sky_miss_pct": 1,
    "ground_leak_pct": 1,
    "sky_iou": -1,
}
ABSOLUTE = {"signed_mean_pct"}

SUBMISSION_ID = re.compile(r"^[0-9a-f]{16}$")
DEFAULT_ROOT = "/mammoth/star_horizon_test_data"
REVIEW = Path("horizon_corpus") / "review.py"

Obj = dict[str, object]
Metrics = dict[str, float]


class Invalid(Exception):
    """The suite's output cannot be judged: the suite goes red, never skip."""


class Refused(Exception):
    def __init__(self, code: int, message: str) -> None:
        super().__init__(message)
        self.code = code
        self.message = message


def obj(value: object, where: str) -> Obj:
    if not isinstance(value, dict):
        raise Invalid(f"{where} is not an object")
    return cast(Obj, value)


def array(value: object, where: str) -> list[object]:
    if not isinstance(value, list):
        raise Invalid(f"{where} is not an array")
    return cast("list[object]", value)


def text_of(value: object, where: str) -> str:
    if not isinstance(value, str) or not value:
        raise Invalid(f"{where} is not a non-empty string")
    return value


def number(value: object, where: str) -> float:
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
        raise Invalid(f"{where} is not a finite number")
    return float(value)


def metrics_of(entry: object, where: str) -> Metrics:
    found = obj(obj(entry, where).get("metrics"), f"{where}.metrics")
    if not found:
        raise Invalid(f"{where}.metrics is empty")
    return {name: number(value, f"{where}.metrics.{name}") for name, value in found.items()}


def load_text(text: str, where: str) -> Obj:
    try:
        document = obj(json.loads(text), where)
    except ValueError as e:
        raise Invalid(f"cannot read {where}: {e}") from e
    if document.get("schema") != SCHEMA:
        raise Invalid(f"{where}: schema is {document.get('schema')!r}, not {SCHEMA}")
    return document


def load(path: Path) -> Obj:
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as e:
        raise Invalid(f"cannot read {path}: {e}") from e
    return load_text(text, str(path))


def inline_records(output: str) -> tuple[str | None, str | None]:
    """The one-line results and baseline records, if the suite printed them; an ERROR line wins."""
    results: str | None = None
    baseline: str | None = None
    for line in output.splitlines():
        line = line.rstrip()
        error = ERROR_LINE.match(line)
        if error:
            raise Invalid(error.group(1))
        found = RESULTS_JSON_LINE.match(line)
        if found:
            results = found.group(1)
        found = BASELINE_JSON_LINE.match(line)
        if found:
            baseline = found.group(1)
    return results, baseline


def results_path(output: str) -> Path:
    found: str | None = None
    for line in output.splitlines():
        error = ERROR_LINE.match(line.rstrip())
        if error:
            raise Invalid(error.group(1))
        match = RESULTS_LINE.match(line.rstrip())
        if match:
            found = match.group(1)
    if found is None:
        raise Invalid("no `HORIZON-CORPUS-RESULTS <path>` line in the suite's output")
    path = Path(found)
    if not path.is_absolute():
        raise Invalid(f"the results path must be absolute: {found}")
    return path


def baseline_path(results: Path) -> Path:
    for directory in results.parents:
        if (directory / BASELINE).is_file():
            return directory / BASELINE
    raise Invalid(f"no {BASELINE} in any folder above {results}")


def aggregates_of(split: Obj, where: str) -> dict[str, Metrics]:
    found = obj(split.get("aggregates"), f"{where}.aggregates")
    return {key: metrics_of(value, f"{where}.aggregates.{key}") for key, value in found.items()}


def samples_of(split: Obj, where: str) -> dict[str, dict[str, Metrics]]:
    """id -> path -> metrics."""
    out: dict[str, dict[str, Metrics]] = {}
    for i, value in enumerate(array(split.get("samples"), f"{where}.samples")):
        at = f"{where}.samples[{i}]"
        row = obj(value, at)
        sample = text_of(row.get("id"), f"{at}.id")
        path = text_of(row.get("path"), f"{at}.path")
        paths = out.setdefault(sample, {})
        if path in paths:
            raise Invalid(f"{at}: {sample} has two {path} rows")
        paths[path] = metrics_of(row, at)
    return out


def compare(current: Metrics, base: Metrics, tolerances: Obj, prefix: str) -> tuple[list[str], list[str]]:
    """(regressions, notes) of one aggregate or one sample path."""
    failures: list[str] = []
    notes: list[str] = []
    for name in sorted(current.keys() | base.keys()):
        if name not in DIRECTIONS:
            raise Invalid(f"unknown metric {name}: this parser does not know which way is worse")
        if name not in current:
            failures.append(f"{prefix}{name}: baseline {base[name]:.6g}, missing from the results")
            continue
        if name not in base:
            notes.append(f"{prefix}{name}: new")
            continue
        if name not in tolerances:
            raise Invalid(f"the baseline has no tolerance for {name}")
        if tolerances[name] is None:  # recorded, not gated
            continue
        tolerance = number(tolerances[name], f"tolerances.{name}")
        if tolerance < 0:
            raise Invalid(f"tolerances.{name} is negative")
        was, now = base[name], current[name]
        change = abs(now) - abs(was) if name in ABSOLUTE else now - was
        if change * DIRECTIONS[name] > tolerance + EPSILON:
            failures.append(
                f"{prefix}{name}: baseline {was:.6g}, current {now:.6g}, "
                f"delta {now - was:+.6g} (tolerance {tolerance:.6g})"
            )
    return failures, notes


def case(name: str, failures: list[str], notes: list[str]) -> Obj:
    out: Obj = {"name": name, "status": "fail" if failures else "pass"}
    detail = "; ".join(failures + notes)
    if detail:
        out["detail"] = detail
    return out


def judge(results: Obj, baseline: Obj) -> list[Obj]:
    tolerances = obj(baseline.get("tolerances"), "baseline.tolerances")
    # A dev sample is judged by `tolerances` overridden metric by metric with `sample_tolerances`.
    sample_tolerances = tolerances | obj(baseline.get("sample_tolerances", {}), "baseline.sample_tolerances")
    base_splits = obj(baseline.get("splits"), "baseline.splits")
    splits = obj(results.get("splits"), "results.splits")
    cases: list[Obj] = []
    for split_name in sorted(splits):
        where = f"splits.{split_name}"
        split = obj(splits[split_name], f"results.{where}")
        base_split = obj(base_splits.get(split_name, {}), f"baseline.{where}")

        current = aggregates_of(split, f"results.{where}")
        base = aggregates_of({"aggregates": {}, **base_split}, f"baseline.{where}")
        for category in sorted(current):
            name = f"category/{split_name}/{category}"
            if category not in base:
                cases.append(case(name, [], ["new"]))
                continue
            cases.append(case(name, *compare(current[category], base[category], tolerances, "")))

        # Holdout scores are aggregates only: its sample rows are never read.
        if split_name != "dev":
            continue
        rows = samples_of(split, f"results.{where}")
        base_rows = samples_of({"samples": [], **base_split}, f"baseline.{where}")
        for sample in sorted(rows):
            name = f"sample/{sample}"
            if sample not in base_rows:
                cases.append(case(name, [], ["new"]))
                continue
            failures: list[str] = []
            notes: list[str] = []
            for path in sorted(rows[sample]):
                if path not in base_rows[sample]:
                    notes.append(f"[{path}] new")
                    continue
                failed, noted = compare(
                    rows[sample][path], base_rows[sample][path], sample_tolerances, f"[{path}] "
                )
                failures += failed
                notes += noted
            cases.append(case(name, failures, notes))
    if not cases:
        raise Invalid("the results hold no category and no sample: nothing was evaluated")
    return cases


def parse(output: str) -> list[Obj]:
    inline_results, inline_baseline = inline_records(output)
    if inline_results is not None or inline_baseline is not None:
        if inline_results is None or inline_baseline is None:
            raise Invalid("only one of the inline results and baseline records is in the suite's output")
        return judge(
            load_text(inline_results, "inline results"), load_text(inline_baseline, "inline baseline")
        )
    results = results_path(output)
    document = load(results)
    return judge(document, load(baseline_path(results)))


def corpus_root() -> str:
    return os.path.abspath(os.environ.get("STAR_HORIZON_CORPUS") or DEFAULT_ROOT)


def in_corpus(root: str, sid: str) -> bool:
    """review.py's in_corpus: the submission already has a corpus folder."""
    return any(
        os.path.isdir(os.path.join(root, "corpus", kind, name))
        for kind in ("stationary", "moving")
        for name in (sid, f"upload-{sid}")
    )


def pending_ids(root: str) -> list[str]:
    """Real incoming/<16 hex> folders with a submission.json, not yet in the corpus; oldest first."""
    base = os.path.join(root, "incoming")
    found: list[tuple[str, str]] = []
    try:
        names = os.listdir(base)
    except OSError:  # the corpus went away (NAS unmounted) since the caller looked
        return []
    for name in names:
        folder = os.path.join(base, name)
        if not SUBMISSION_ID.match(name) or os.path.islink(folder) or not os.path.isdir(folder):
            continue
        try:
            with open(os.path.join(folder, "submission.json"), encoding="utf-8") as f:
                sub = json.load(f)
        except (OSError, ValueError):
            continue
        if not isinstance(sub, dict) or in_corpus(root, name):
            continue
        created = cast(Obj, sub).get("created")
        found.append((created if isinstance(created, str) else "", name))
    return [name for _, name in sorted(found)]


def notice_check() -> Obj:
    root = corpus_root()
    if not os.path.isdir(os.path.join(root, "incoming")):
        print(f"horizon-corpus: no {root}/incoming (corpus not mounted?)", file=sys.stderr, flush=True)
        return {"show": False}
    ids = pending_ids(root)
    if not ids:
        return {"show": False}
    count = len(ids)
    return {
        "show": True,
        "text": f"{count} horizon submission{'' if count == 1 else 's'} to review",
        "detail": ", ".join(ids),
        "action_label": "Review",
    }


def notice_act(params: Obj) -> Obj:
    project_dir = params.get("project_dir")
    if not isinstance(project_dir, str) or not project_dir:
        raise Refused(-32002, "notice.act needs a string `project_dir`")
    script = Path(project_dir) / REVIEW
    if not script.is_file():
        raise Refused(-32002, f"no {REVIEW} in {project_dir}")
    python = os.environ.get("STAR_HORIZON_REVIEW_PYTHON") or (
        "/usr/bin/python3" if os.path.exists("/usr/bin/python3") else sys.executable
    )
    log = os.environ.get("STAR_HORIZON_NOTICE_LOG") or os.path.join(
        tempfile.gettempdir(), "horizon-corpus-notice.log"
    )
    try:
        with open(log, "ab") as out:
            subprocess.Popen(
                [python, str(script), "--open"],
                cwd=project_dir,
                stdin=subprocess.DEVNULL,
                stdout=out,
                stderr=out,
                start_new_session=True,
            )
    except OSError as e:
        raise Refused(-32002, f"cannot start {script}: {e}") from e
    return {"ok": True, "message": "Opening the review page"}


def handle(method: str, params: Obj) -> Obj | None:
    if method == "initialize":
        return {
            "protocol": 3,
            "name": NAME,
            "version": VERSION,
            "provides": list(PROVIDES),
            "config_schema": {"type": "object"},
        }
    if method == "shutdown":
        return None
    if method == "parser.parse":
        output = params.get("text")
        if not isinstance(output, str):
            raise Refused(-32002, "parser.parse needs a string `text`")
        try:
            return {"tests": parse(output)}
        except Exception as e:  # whatever went wrong, the suite must go red with a reason
            raise Refused(-32002, f"horizon-corpus: {e}") from e
    if method == "notice.check":
        return notice_check()
    if method == "notice.act":
        return notice_act(params)
    raise Refused(-32601, f"unknown method {method}")


def main() -> None:
    for line in sys.stdin:
        if not line.strip():
            continue
        message = cast(Obj, json.loads(line))
        if "id" not in message:
            continue
        method = str(message.get("method"))
        reply: Obj = {"jsonrpc": "2.0", "id": message["id"]}
        try:
            reply["result"] = handle(method, cast(Obj, message.get("params") or {}))
        except Refused as e:
            reply["error"] = {"code": e.code, "message": e.message}
        print(json.dumps(reply), flush=True)
        if method == "shutdown":
            break


if __name__ == "__main__":
    main()
