# SPDX-License-Identifier: GPL-3.0-or-later
"""The nightly horizon corpus run (horizon_corpus/README.md, docs/stages/s1458.md, docs/stages/s2167.md), two MASON
`command` schedules:

    python3 horizon_corpus/nightly.py eval     # on a node: link, build, score the dev split, write the report
    python3 horizon_corpus/nightly.py file     # on the coordinator: file tasks; never builds

`eval` skips when nothing relevant changed, otherwise scores the dev split at the tip and writes
<corpus>/reports/<date>/ with a completion marker (`eval.complete.json`) last. It makes no `mason` call and looks up no
main checkout. `file` files one task to land accepted submissions missing from the manifest, then, for the newest
complete eval it has not processed, writes `report.md`, groups the samples that miss their target into clusters and
proposes at most two MASON tasks, one open task per cluster. A report without a valid marker is half written: ignored.

A failure prints `HORIZON-NIGHTLY-ERROR <why>` and exits 1. Standard library only, Python 3.9 or newer.
"""

from __future__ import annotations

import argparse
import datetime
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from collections.abc import Callable, Mapping
from pathlib import Path
from typing import Any

import baseline

REPO = baseline.HERE.parent
MANIFEST = baseline.MANIFEST.relative_to(REPO)

# The [impact] globs of .mason/mason.toml that select test-horizon-corpus (pipeline's tests keep them equal).
CODE_GLOBS = (
    "horizon_corpus/gate.sh",
    "horizon_corpus/run_eval.sh",
    "horizon_corpus/baseline.py",
    "horizon_corpus/baseline.json",
    "horizon_test_bench/Package.swift",
    "horizon_test_bench/Package.resolved",
    "horizon_test_bench/Sources/**",
    "horizon_test_bench/corpus/**",
    ".mason/extensions/horizon-corpus/**",
    "StarCore/Sources/StarCore/*Horizon*",
    "StarCpp/Sources/StarCpp/*Horizon*",
    "StarCpp/Sources/StarCpp/RandomWalker*",
)
DETECTION_FILES = (
    "StarCore/Sources/StarCore/CombinedHorizonDetector.swift",
    "StarCore/Sources/StarCore/TemporalHorizonDetector.swift",
    "StarCore/Sources/StarCore/HorizonBoundaryRefiner.swift",
    "StarCpp/Sources/StarCpp/RandomWalkerHorizon.cpp",
    "StarCpp/Sources/StarCpp/SkyTrackingHorizon.cpp",
)
# What the band paths run (the painter's band fit), for the tasks of its failure modes.
BAND_FILES = (
    "StarCore/Sources/StarCore/FrameHorizonProcessor.swift",
    "StarCore/Sources/StarCore/CombinedHorizonDetector.swift",
    "StarCore/Sources/StarCore/HorizonInteraction.swift",
)
BAND_PATHS = ("band-guided", "band-simulated")
# What star showed a submitter before they corrected it; fixed per sample, so it has no failure modes.
FIRST_FIT_PATH = "first-fit"
FIRST_FIT_METRICS = ("mean_error_pct", "p95_error_pct", "columns_off_pct")

# A sample misses its target above these, in percent.
EXACT_MEAN_PCT = 1.0
EXACT_P95_PCT = 3.0
APPROXIMATE_PCT = 2.0

MODES = {
    "line-too-high": "the detected line is too high: sky is called ground (clouds, glow, a second dark edge)",
    "line-too-low": "the detected line is too low: ground is called sky (snow, lit foreground, tree tops)",
    "local-spikes": "the line is right on average but far off in places",
    "sky-miss": "painted sky is detected as ground",
    "ground-leak": "painted ground well below the line is detected as sky",
    "band-line-too-high": "the band fit's line is too high: sky is called ground inside the user's band",
    "band-line-too-low": "the band fit's line is too low: ground is called sky inside the user's band",
    "band-local-spikes": "the band fit's line is right on average but far off in places",
    "band-sky-miss": "painted sky is detected as ground by the band-guided fit",
    "band-ground-leak": "painted ground well below the band fit's line is detected as sky",
}
# The metric that measures how bad each mode is.
MODE_METRIC = {
    "line-too-high": "mean_error_pct",
    "line-too-low": "mean_error_pct",
    "local-spikes": "p95_error_pct",
    "sky-miss": "sky_miss_pct",
    "ground-leak": "ground_leak_pct",
    "band-line-too-high": "mean_error_pct",
    "band-line-too-low": "mean_error_pct",
    "band-local-spikes": "p95_error_pct",
    "band-sky-miss": "sky_miss_pct",
    "band-ground-leak": "ground_leak_pct",
}

TASKS_PER_RUN = 2
EVIDENCE_ROWS = 20
CLOSED_STATES = ("landed", "canceled")
LANDING_KEY = "landing"
HISTORY_FILE = "filed_history.json"
MARKER = "eval.complete.json"
# Landed tasks for one sample set that still misses, after which the nightly files no more and asks the owner.
LANDED_LIMIT = 2
# Tasks filed before the history existed, per cluster key (precision/mode/tag). The sample ids behind them are not
# known, so each is adopted once, by the first failing signature that carries the key after this landed.
SEED_HISTORY: dict[str, list[int]] = {
    "exact/line-too-high/untagged": [1588, 1592, 1595, 1616, 1628, 1662],
    "exact/local-spikes/untagged": [1589, 1593, 1596, 1617, 1629, 1663],
}

Doc = dict[str, Any]
Mason = Callable[[list[str]], str]
Evaluate = Callable[[Path], None]


class Failure(Exception):
    pass


# ---- clusters ----


def base_path(path: str) -> str:
    """A row's path without the precision suffix of a mixed sample's second row (`per-frame/exact`)."""
    return path.split("/", 1)[0]


def failure_modes(precision: str, metrics: Mapping[str, float], path: str = "per-frame") -> list[str]:
    """The ways a sample misses its target; none for one that meets it or whose mask is unreviewed.

    The band paths (`band-guided`, `band-simulated`) have their own family (`band-` modes): their failures are the
    band fit's, not the detectors'."""
    path = base_path(path)
    if path == FIRST_FIT_PATH:
        return []
    if path in BAND_PATHS:
        return ["band-" + mode for mode in failure_modes(precision, metrics)]
    if precision == "exact":
        mean, p95 = metrics["mean_error_pct"], metrics["p95_error_pct"]
        if mean <= EXACT_MEAN_PCT and p95 <= EXACT_P95_PCT:
            return []
        signed = metrics["signed_mean_pct"]
        if mean <= EXACT_MEAN_PCT or signed == 0:
            return ["local-spikes"]
        return ["line-too-high" if signed < 0 else "line-too-low"]
    if precision == "approximate":
        return [
            mode
            for mode, metric in (("sky-miss", "sky_miss_pct"), ("ground-leak", "ground_leak_pct"))
            if metrics[metric] > APPROXIMATE_PCT
        ]
    return []


class Cluster:
    def __init__(self, precision: str, mode: str, tag: str) -> None:
        self.precision = precision
        self.mode = mode
        self.tag = tag
        self.tags = [tag]
        self.rows: list[Doc] = []

    @property
    def key(self) -> str:
        return f"{self.precision}/{self.mode}/{self.tag}"

    @property
    def keys(self) -> list[str]:
        """One key per tag: clusters that differ only by tag are one cluster with several."""
        return [f"{self.precision}/{self.mode}/{tag}" for tag in self.tags]

    @property
    def signature(self) -> str:
        return f"{self.precision}/{self.mode}/{json.dumps(self.ids)}"

    @property
    def ids(self) -> list[str]:
        return sorted({row["id"] for row in self.rows})

    @property
    def error(self) -> float:
        metric = MODE_METRIC[self.mode]
        return sum(row["metrics"][metric] for row in self.rows) / len(self.rows)


def clusters_of(results: Doc) -> list[Cluster]:
    """The dev split's failing samples by (precision, mode, tag): most samples first, then the larger error."""
    if results.get("schema") != 1:
        raise Failure(f"results schema is {results.get('schema')!r}, not 1")
    found: dict[str, Cluster] = {}
    for row in results["splits"]["dev"]["samples"]:
        for mode in failure_modes(row["precision"], row["metrics"], row["path"]):
            for tag in sorted(set(row["tags"])) or ["untagged"]:
                cluster = Cluster(row["precision"], mode, tag)
                rows = found.setdefault(cluster.key, cluster).rows
                if mode.startswith("band-"):
                    add_worse(rows, row, MODE_METRIC[mode])
                else:
                    rows.append(row)
    merged: dict[str, Cluster] = {}
    for cluster in found.values():
        same = merged.setdefault(cluster.signature, cluster)
        if same is not cluster:
            same.tags = sorted(same.tags + cluster.tags)
            same.tag = same.tags[0]
    return sorted(merged.values(), key=lambda c: (-len(c.ids), -c.error, c.key))


def add_worse(rows: list[Doc], row: Doc, metric: str) -> None:
    """One row per sample: a sample failing on both band paths keeps the one worse by `metric`."""
    for i, other in enumerate(rows):
        if other["id"] == row["id"]:
            if row["metrics"][metric] > other["metrics"][metric]:
                rows[i] = row
            return
    rows.append(row)


def matches(glob: str, path: str) -> bool:
    """MASON's globs: `*` within one path segment, `**` across segments."""

    def walk(pattern: list[str], parts: list[str]) -> bool:
        if not pattern:
            return not parts
        head, rest = pattern[0], pattern[1:]
        if head == "**":
            return any(walk(rest, parts[n:]) for n in range(len(parts) + 1))
        if not parts:
            return False
        segment = "".join(".*" if c == "*" else "." if c == "?" else re.escape(c) for c in head)
        return re.fullmatch(segment, parts[0]) is not None and walk(rest, parts[1:])

    return walk(glob.split("/"), path.split("/"))


# ---- text ----


def one_line(text: object) -> str:
    """Corpus ids and tags come from submitters: never let one start a line or a heading of a task body."""
    return " ".join(str(text).splitlines())


def metrics_text(metrics: Mapping[str, float]) -> str:
    return " ".join(f"{key}={metrics[key]:.3f}" for key in sorted(metrics))


def overlay_of(report: Path, row: Doc) -> str:
    """The overlay corpus-eval wrote for a row; it keeps only each category's worst samples."""
    directory = report / "overlays" / str(row["category"]).replace("/", "_")
    name = re.compile(r"\d+-" + re.escape(row["id"]) + r"\.png")
    if directory.is_dir():
        for path in sorted(directory.iterdir()):
            if name.fullmatch(path.name):
                return str(path)
    return "no overlay"


def evidence_lines(cluster: Cluster, report: Path) -> list[str]:
    metric = MODE_METRIC[cluster.mode]
    rows = sorted(cluster.rows, key=lambda r: (-r["metrics"][metric], r["id"], r["path"]))
    lines = [
        f"- {one_line(r['id'])} ({one_line(r['path'])} path): {metrics_text(r['metrics'])}; "
        f"overlay: {one_line(overlay_of(report, r))}"
        for r in rows[:EVIDENCE_ROWS]
    ]
    if len(rows) > EVIDENCE_ROWS:
        lines.append(f"- and {len(rows) - EVIDENCE_ROWS} more rows: see {report / 'results.json'}")
    return lines


def task_title(cluster: Cluster) -> str:
    count = len(cluster.ids)
    return (
        f"Horizon detection: {cluster.mode} on {count} {cluster.precision} corpus "
        f"sample{'' if count == 1 else 's'} ({'tag' if len(cluster.tags) == 1 else 'tags'} "
        f"{', '.join(one_line(t) for t in cluster.tags)})"
    )[:200]


def task_body(cluster: Cluster, report: Path, sha: str) -> str:
    ids = ", ".join(one_line(i) for i in cluster.ids)
    lines = [
        "## Goal",
        f"Horizon detection no longer fails on this cluster of dev corpus samples: {MODES[cluster.mode]}.",
        "",
        "## Evidence",
        f"Filed by horizon_corpus/nightly.py from `corpus-eval --split dev` at {sha}.",
        f"Cluster `{one_line(cluster.key)}`; tags: {', '.join(one_line(t) for t in cluster.tags)}; samples: {ids}.",
        f"Report: {report / 'report.md'}",
        "Overlays show the painted line in green and the detected one in red.",
        "",
        *evidence_lines(cluster, report),
        "",
        "## Detection files",
        *[f"- {path}" for path in (BAND_FILES if cluster.mode.startswith("band-") else DETECTION_FILES)],
        "",
        "## Acceptance criteria",
        (
            f"- A1: {MODE_METRIC[cluster.mode]} improves on the samples above — check: "
            "`corpus-eval --split dev` before and after"
        ),
        "- A2: the other corpus samples do not regress — check: suite test-horizon-corpus stays green",
        "",
        "## Out of scope",
        "Other failure clusters, and changes to the corpus, its masks or the gate's tolerances.",
    ]
    return "\n".join(lines) + "\n"


def landing_body(ids: list[str], main_manifest: Path | None, entries_dir: Path | None = None) -> str:
    where = (
        [
            f"`ingest accept` wrote their manifest entries to {entries_dir}/<id>.entry.json (review.py keeps the "
            "main checkout clean).",
            "",
            "## Approach",
            f"- Append the entry of each id above, from {entries_dir}/<id>.entry.json, to `samples` in {MANIFEST} in "
            "your worktree.",
        ]
        if entries_dir is not None
        else [
            f"`ingest accept` wrote their manifest entries to {main_manifest} (the main checkout).",
            "",
            "## Approach",
            f"- Copy the entries of these ids from {main_manifest} into {MANIFEST} in your worktree.",
        ]
    )
    return "\n".join(
        [
            "## Goal",
            "The accepted horizon corpus submissions below are on the base branch, in manifest and baseline.",
            "",
            "## Context",
            *[f"- {one_line(i)}" for i in ids],
            "",
            *where,
            "- Run `mason run --needs compile --exclusive -- horizon_corpus/update_baseline.sh`.",
            f"- Commit {MANIFEST} and horizon_corpus/baseline.json together.",
            "",
            "## Acceptance criteria",
            (
                "- A1: every id above is in the manifest and the baseline was made from it — check: "
                "suite test-horizon-corpus"
            ),
        ]
    ) + "\n"


def first_fit_lines(results: Doc) -> list[str]:
    """The per-star-version table of the dev first-fit rows; empty when there are none."""
    by_version: dict[str, list[Doc]] = {}
    for row in results.get("splits", {}).get("dev", {}).get("samples") or []:
        if base_path(row.get("path") or "") == FIRST_FIT_PATH:
            for version in row.get("star_versions") or ["unknown"]:
                by_version.setdefault(version, []).append(row)
    if not by_version:
        return []

    def mean(rows: list[Doc], metric: str) -> str:
        values = [r["metrics"][metric] for r in rows if metric in r["metrics"]]
        return f"{sum(values) / len(values):.3f}" if values else "-"

    lines = [
        "",
        "## User correction (first fit)",
        "",
        "The automatic horizon each submitter was shown, against what they corrected it to, by star version.",
        "",
        "| star version | samples | frames | mean_error_pct | p95_error_pct | columns_off_pct |",
        "| --- | --- | --- | --- | --- | --- |",
    ]
    for version in sorted(by_version):
        rows = by_version[version]
        frames = sum(r.get("frame_count", len(r.get("frames") or [None])) for r in rows)
        cells = [mean(rows, m) for m in FIRST_FIT_METRICS]
        lines.append(f"| {one_line(version)} | {len({r['id'] for r in rows})} | {frames} | " + " | ".join(cells) + " |")
    return lines


def report_text(sha: str, summary: str, clusters: list[Cluster], report: Path, results: Doc | None = None) -> str:
    lines = [f"# Horizon nightly, {report.name}", "", f"- star: `{sha}`", "", summary.rstrip(), "", "## Clusters"]
    if not clusters:
        lines += ["", "No dev sample misses its target."]
    for c in clusters:
        lines += [
            "",
            f"### {one_line(c.key)}",
            "",
            f"{len(c.ids)} sample(s), mean {MODE_METRIC[c.mode]} {c.error:.3f}. {MODES[c.mode]}.",
            "",
            *evidence_lines(c, report),
        ]
    lines += first_fit_lines(results or {})
    return "\n".join(lines) + "\n"


# ---- files ----


def read_object(path: Path) -> Doc:
    """A JSON object file of our own; absent is empty, unreadable or corrupt is an error."""
    if not path.exists():
        return {}
    return baseline.load(path)


def write_atomic(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + ".tmp")
    temporary.write_text(text, encoding="utf-8")
    os.replace(temporary, path)


def write_json(path: Path, document: Doc) -> None:
    write_atomic(path, json.dumps(document, indent=2, sort_keys=True) + "\n")


def corpus_ids(root: Path) -> list[str]:
    return sorted(
        path.parent.name for kind in ("stationary", "moving") for path in root.glob(f"corpus/{kind}/*/submission.json")
    )


def git(repo: Path, *args: str) -> str:
    done = subprocess.run(["git", "-C", str(repo), *args], check=True, capture_output=True, text=True, timeout=300)
    return done.stdout


# ---- the run ----


class Nightly:
    def __init__(
        self,
        repo: Path,
        root: Path,
        env: Mapping[str, str],
        date: str,
        mason: Mason,
        evaluate: Evaluate,
    ) -> None:
        self.repo = repo
        self.root = root
        self.env = env
        self.date = date
        self.mason = mason
        self.evaluate = evaluate
        self.reports = root / "reports"
        self.filed_path = self.reports / "filed.json"
        self.state_path = self.reports / "state.json"
        self.clusters_path = self.reports / "filed_clusters.json"
        self.history_path = self.reports / HISTORY_FILE

    def run_eval(self) -> None:
        """Node mode: no mason call, no main checkout."""
        self.require_root()
        self.check_reports_writable()
        state = read_object(self.state_path)
        ids = corpus_ids(self.root)
        sha = self.env.get("MASON_BASE_SHA") or git(self.repo, "rev-parse", "HEAD").strip()
        if self.unchanged(sha, ids, state):
            print("horizon-nightly: no new corpus folder, manifest or horizon code change; eval skipped")
            return
        report = self.reports / self.date
        # A rerun on one day must never leave the old marker beside half-copied new files.
        (report / MARKER).unlink(missing_ok=True)
        report = self.evaluate_into_report()
        write_json(
            report / MARKER,
            {
                "schema": 1,
                "sha": sha,
                "corpus_ids": ids,
                "date": self.date,
                "completed_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
            },
        )
        print(f"horizon-nightly: eval complete; report in {report}")

    def run_file(self) -> None:
        """Coordinator mode: files tasks from a finished eval; never builds."""
        self.require_root()
        filed = read_object(self.filed_path)
        state = read_object(self.state_path)
        ids = corpus_ids(self.root)
        self.file_landing(ids, filed)
        found = self.find_complete_eval()
        if found is None:
            print("horizon-nightly: no complete eval to file")
            return
        report, marker = found
        if state.get("eval") == {"date": marker["date"], "completed_at": marker["completed_at"]}:
            print(f"horizon-nightly: eval of {report.name} already filed; nothing new")
            return
        sha = marker["sha"]
        results = baseline.load(report / "results.json")
        clusters = clusters_of(results)
        summary = (report / "summary.md").read_text(encoding="utf-8")
        text = report_text(sha, summary, clusters, report, results)
        write_atomic(report / "report.md", text)
        tasks = self.file_clusters(clusters, filed, report, sha, report.name)
        write_atomic(report / "report.md", text + "\n".join(["", "## Tasks", "", *tasks]) + "\n")
        write_json(
            self.state_path,
            {
                "sha": sha,
                "corpus_ids": marker["corpus_ids"],
                "eval": {"date": marker["date"], "completed_at": marker["completed_at"]},
            },
        )
        print(f"horizon-nightly: {len(clusters)} cluster(s); report in {report}")

    def require_root(self) -> None:
        if not self.root.is_dir():
            raise Failure(f"horizon corpus root does not exist: {self.root} (set {baseline.ROOT_VARIABLE})")

    def check_reports_writable(self) -> None:
        """Fails in seconds, before the build, when this user cannot write the share's reports folder."""
        probe = self.reports / f".write-probe-{os.getpid()}"
        try:
            self.reports.mkdir(parents=True, exist_ok=True)
            probe.write_text("probe", encoding="utf-8")
            probe.unlink()
        except OSError as e:
            raise Failure(f"cannot write {self.reports}: {e}") from e

    def find_complete_eval(self) -> tuple[Path, Doc] | None:
        """The newest report folder whose marker parses and whose files are all there; others are half written."""
        if not self.reports.is_dir():
            return None
        for report in sorted((p for p in self.reports.iterdir() if p.is_dir()), key=lambda p: p.name, reverse=True):
            try:
                marker = json.loads((report / MARKER).read_text(encoding="utf-8"))
            except (OSError, ValueError):
                continue
            ok = (
                isinstance(marker, dict)
                and marker.get("schema") == 1
                and all(k in marker for k in ("sha", "corpus_ids", "date", "completed_at"))
                and (report / "results.json").is_file()
                and (report / "summary.md").is_file()
            )
            if ok:
                return report, marker
        return None

    def unchanged(self, sha: str, ids: list[str], state: Doc) -> bool:
        last = self.env.get("MASON_LAST_SUCCESS_SHA")
        if not last or not state or set(ids) - set(state["corpus_ids"]):
            return False
        try:
            # --no-renames: a horizon file moved elsewhere must still name its old path.
            changed = git(self.repo, "diff", "--name-only", "--no-renames", last, sha)
        except subprocess.CalledProcessError as e:
            print(f"horizon-nightly: cannot diff {last}..{sha}, evaluating: {e.stderr.strip()}")
            return False
        return not any(matches(glob, path) for path in changed.splitlines() for glob in CODE_GLOBS)

    def evaluate_into_report(self) -> Path:
        # Evaluated locally (run_eval.sh removes its output directory), then copied to the share.
        out = self.repo / ".build" / "horizon-nightly"
        self.evaluate(out)
        report = self.reports / self.date
        report.mkdir(parents=True, exist_ok=True)
        for name in ("results.json", "summary.md"):
            shutil.copyfile(out / name, report / name)
        overlays = report / "overlays"
        if overlays.exists():
            shutil.rmtree(overlays)
        if (out / "overlays").is_dir():
            shutil.copytree(out / "overlays", overlays, copy_function=shutil.copyfile)
        return report

    def is_open(self, key: str, filed: Doc) -> bool:
        if key not in filed:
            return False
        shown = json.loads(self.mason(["task", "show", str(filed[key]), "--json"]))
        return shown["state"] not in CLOSED_STATES

    def add_task(self, key: str, title: str, body: str, filed: Doc, *flags: str) -> int:
        project = self.env.get("MASON_PROJECT") or "star"
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "body.md"
            path.write_text(body, encoding="utf-8")
            args = ["task", "add", title, "--project", project, *flags, "--body-file", str(path), "--json"]
            task = int(json.loads(self.mason(args))["task"])
        filed[key] = task
        # At once: a later failure must not file this one again tomorrow.
        write_json(self.filed_path, filed)
        print(f"horizon-nightly: filed task #{task}: {title}")
        return task

    def file_landing(self, ids: list[str], filed: Doc) -> None:
        listed = {sample["id"] for sample in baseline.load(self.repo / MANIFEST).get("samples", [])}
        # review.py files a task of its own for what it accepts (`landing:<id>`): not again here while it is open
        unlanded = [i for i in ids if i not in listed and not self.is_open(f"{LANDING_KEY}:{i}", filed)]
        if not unlanded or self.is_open(LANDING_KEY, filed):
            return
        common = git(self.repo, "rev-parse", "--git-common-dir").strip()
        main_manifest = (self.repo / common).resolve().parent / MANIFEST
        title = f"Land horizon corpus additions: {', '.join(one_line(i) for i in unlanded)}"
        if len(title) > 200:
            title = title[:197] + "..."
        entries = self.reports / "landing"
        kept = entries if all((entries / f"{i}.entry.json").is_file() for i in unlanded) else None
        self.add_task(LANDING_KEY, title, landing_body(unlanded, main_manifest, kept), filed)

    def file_landing_for(self, ids: list[str], entries_dir: Path) -> int | None:
        """One queued task that lands `ids` (accepted in review.py, entries in `entries_dir`); None if all have one."""
        filed = read_object(self.filed_path)
        ids = [i for i in ids if not self.is_open(f"{LANDING_KEY}:{i}", filed)]
        if not ids:
            return None
        title = f"Land horizon corpus additions: {', '.join(one_line(i) for i in ids)}"
        if len(title) > 200:
            title = title[:197] + "..."
        task = self.add_task(f"{LANDING_KEY}:{ids[0]}", title, landing_body(ids, None, entries_dir), filed)
        for i in ids[1:]:
            filed[f"{LANDING_KEY}:{i}"] = task
        write_json(self.filed_path, filed)
        return task

    def file_clusters(
        self, clusters: list[Cluster], filed: Doc, report: Path, sha: str, date: str
    ) -> list[str]:
        """Proposes tasks for the largest clusters without an open one; returns the report's task lines.

        A signature (precision, mode, sample ids) with a canceled task, or LANDED_LIMIT landed ones, that still
        misses is not filed again: the report names it for the owner. Such clusters do not use the run's quota."""
        lines: list[str] = []
        new = 0
        # signature (precision, mode, sample ids) -> task: a tag added later finds the task filed without it
        signed = read_object(self.clusters_path)
        history = read_object(self.history_path)
        sigs: Doc = history.setdefault("signatures", {})
        seeded: list[str] = history.setdefault("seeded", [])
        states: dict[int, str] = {}

        def state_of(task: int) -> str:
            if task not in states:
                states[task] = json.loads(self.mason(["task", "show", str(task), "--json"]))["state"]
            return states[task]

        for cluster in clusters:
            if new == TASKS_PER_RUN:
                break
            entries: list[Doc] = sigs.get(cluster.signature, [])
            if not entries:
                for k in cluster.keys:
                    if k in SEED_HISTORY and k not in seeded:
                        entries = [{"task": t, "error": None, "date": None} for t in SEED_HISTORY[k]]
                        sigs[cluster.signature] = entries
                        seeded.append(k)
                        write_json(self.history_path, history)
                        break
            open_task = next(
                (
                    source[k]
                    for k, source in [*((k, filed) for k in cluster.keys), (cluster.signature, signed)]
                    if self.is_open(k, source)
                ),
                None,
            )
            if open_task is None:
                open_task = next((e["task"] for e in entries if state_of(e["task"]) not in CLOSED_STATES), None)
            if open_task is not None:
                for k in cluster.keys:
                    filed[k] = open_task
                signed[cluster.signature] = open_task
                if open_task not in [e["task"] for e in entries]:
                    entry = {"task": open_task, "error": None, "date": None}
                    sigs.setdefault(cluster.signature, entries).append(entry)
                    write_json(self.history_path, history)
                write_json(self.filed_path, filed)
                write_json(self.clusters_path, signed)
                lines.append(f"- {one_line(cluster.key)}: task #{open_task} is still open")
                continue
            landed = [e for e in entries if state_of(e["task"]) == "landed"]
            canceled = [e for e in entries if state_of(e["task"]) == "canceled"]
            if canceled or len(landed) >= LANDED_LIMIT:
                lines.append(self.blocked_line(cluster, entries, landed, canceled))
                continue
            body = task_body(cluster, report, sha)
            task = self.add_task(cluster.key, task_title(cluster), body, filed, "--proposed")
            for k in cluster.keys:
                filed[k] = task
            signed[cluster.signature] = task
            sigs.setdefault(cluster.signature, entries).append({"task": task, "error": cluster.error, "date": date})
            states[task] = "proposed"
            write_json(self.filed_path, filed)
            write_json(self.clusters_path, signed)
            write_json(self.history_path, history)
            lines.append(f"- {one_line(cluster.key)}: proposed task #{task}")
            new += 1
        return lines or ["None."]

    @staticmethod
    def blocked_line(cluster: Cluster, entries: list[Doc], landed: list[Doc], canceled: list[Doc]) -> str:
        def error(e: Doc) -> str:
            return "error n/a" if e["error"] is None else f"error {e['error']:.3f}"

        why = f"{len(canceled)} canceled" if canceled else f"{len(landed)} landed"
        done = [f"#{e['task']} landed ({error(e)})" for e in landed] + [
            f"#{e['task']} canceled ({error(e)})" for e in canceled
        ]
        over_time = " -> ".join(["n/a" if e["error"] is None else f"{e['error']:.3f}" for e in entries])
        return (
            f"- {one_line(cluster.key)}: not filed, earlier tasks did not cure it ({why}): {', '.join(done)}; "
            f"all tasks for it: {', '.join('#' + str(e['task']) for e in entries)}; "
            f"{MODE_METRIC[cluster.mode]} over time: {over_time} -> now {cluster.error:.3f}; owner to decide"
        )


# ---- the real mason and eval ----


def mason_cli(env: Mapping[str, str]) -> Mason:
    binary = env.get("MASON_BIN") or str(Path.home() / ".config/mason/bin/mason")

    def call(args: list[str]) -> str:
        done = subprocess.run(
            [binary, *args], check=False, capture_output=True, text=True, env=dict(env), timeout=300
        )
        if done.returncode != 0:
            why = (done.stderr or done.stdout).strip()
            raise Failure(f"mason {args[0]} {args[1]} exited {done.returncode}: {why}")
        return done.stdout

    return call


def corpus_eval(repo: Path, root: Path, env: Mapping[str, str]) -> Evaluate:
    def evaluate(out: Path) -> None:
        baseline.preflight(repo / MANIFEST)
        child = dict(env, STAR_USE_GPU_FOR_MERGE="0")
        child[baseline.ROOT_VARIABLE] = str(root)
        for command in (
            ["bash", ".mason/scripts/link-artifacts.sh"],
            ["bash", ".mason/scripts/seed-swiftpm.sh", "horizon_test_bench"],
            ["bash", "horizon_corpus/run_eval.sh", str(out), "dev"],
        ):
            sys.stdout.flush()
            subprocess.run(command, check=True, cwd=repo, env=child)

    return evaluate


def refuse_mason(args: list[str]) -> str:
    raise Failure(f"eval mode makes no mason call: mason {' '.join(args[:2])}")


def refuse_build(out: Path) -> None:
    raise Failure("file mode never builds")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("mode", choices=("eval", "file"), help="eval: on a node; file: on the coordinator")
    mode = parser.parse_args(argv if argv is not None else sys.argv[1:]).mode
    env = dict(os.environ)
    root = Path(env.get(baseline.ROOT_VARIABLE) or baseline.DEFAULT_ROOT)
    nightly = Nightly(
        repo=REPO,
        root=root,
        env=env,
        date=datetime.date.today().isoformat(),
        mason=refuse_mason if mode == "eval" else mason_cli(env),
        evaluate=corpus_eval(REPO, root, env) if mode == "eval" else refuse_build,
    )
    try:
        nightly.run_eval() if mode == "eval" else nightly.run_file()
    except (Failure, baseline.Failure, OSError, KeyError, TypeError, ValueError, subprocess.SubprocessError) as e:
        print(f"HORIZON-NIGHTLY-ERROR {e}", flush=True)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
