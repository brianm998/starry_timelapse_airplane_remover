"""The starpipe command line (plan §12)."""

from __future__ import annotations

import contextlib
import json
import os
import plistlib
import signal
import subprocess
import sys
import time
from pathlib import Path
from typing import Any, cast

import click

from . import config as config_mod
from . import doctor as doctor_mod
from . import gitutil, heavy
from .checks import impact, runner


def _say(message: str) -> None:
    click.echo(message, err=True)


@click.group()
@click.version_option(package_name="starpipe", prog_name="starpipe")
def main() -> None:
    """Automated development pipeline for star."""


@main.command(context_settings={"ignore_unknown_options": True})
@click.option("--priority", type=click.IntRange(0, 2), default=None,
              help="Ignored: masond ranks by who asks (a ticket stage, a person, a MASON task).")
@click.option("--status", "show_status", is_flag=True, help="Show what masond holds, then exit.")
@click.argument("command", nargs=-1, type=click.UNPROCESSED)
def heavy_cmd(priority: int | None, show_status: bool, command: tuple[str, ...]) -> None:
    """Run COMMAND queued in masond (`mason run`): starpipe heavy -- swift test ..."""
    if show_status:
        st = heavy.status()
        for h in st.holders:
            where = f" {h.stage}" if h.stage else ""
            click.echo(f"holder  {h.ticket or 'other'}{where}  {h.cmd}  {','.join(h.slots) or '?'}")
        if not st.holders:
            click.echo("idle (masond keeps the queue: `mason resources`)")
        return
    if not command:
        raise click.UsageError("no command given")
    code, _wait = heavy.run(list(command), priority=priority, report=_say)
    sys.exit(code)


main.add_command(heavy_cmd, "heavy")


@main.command()
def freeze() -> None:
    """Stop all automated work: `mason pause --mode all` plus an exclusive hold in masond, until `starpipe thaw`."""
    from . import pause as paused

    try:
        pid = paused.pause()
    except RuntimeError as exc:
        raise click.ClickException(str(exc)) from exc
    click.echo(f"frozen (holder pid {pid}): nothing starts in masond; a run already going is not stopped. `starpipe thaw` lets go")


@main.command()
def thaw() -> None:
    """Let go of the hold and the pause `starpipe freeze` took."""
    from . import pause as paused

    try:
        click.echo("thawed" if paused.resume() else "was not frozen")
    except RuntimeError as exc:
        raise click.ClickException(str(exc)) from exc


@main.command()
@click.option("--tier", type=click.Choice(["t0", "t1", "all"]), default="all", show_default=True)
@click.option("--diff", "base", default=None, help="Base ref (default origin/develop, else develop).")
@click.option("--paths", multiple=True, help="Explain / run for these paths instead of the git diff.")
@click.option("--explain", is_flag=True, help="Print which checks the change triggers and why; run nothing.")
@click.option("--allow-skips", is_flag=True, help="Do not treat skipped tests as red.")
@click.option("--worktree", type=click.Path(exists=True, file_okay=False, path_type=Path), default=Path.cwd)
@click.option("--json", "as_json", is_flag=True)
def check(tier: str, base: str | None, paths: tuple[str, ...], explain: bool, allow_skips: bool,
          worktree: Path, as_json: bool) -> None:
    """Run (or explain) the checks a change needs."""
    root = gitutil.repo_root(worktree)
    base_ref = gitutil.resolve_base(root, base)
    changed = list(paths) or gitutil.changed_paths(root, base_ref)
    plan = impact.plan_for(changed)
    tiers = {"t0", "t1"} if tier == "all" else {tier}

    if explain:
        if as_json:
            click.echo(json.dumps({"changed": changed, "t0": plan.t0, "builds": plan.builds,
                                   "tests": plan.tests, "reasons": plan.reasons, "unmapped": plan.unmapped}))
            return
        click.echo(f"{len(changed)} changed path(s) against {base_ref}")
        for label, ids in (("T0", plan.t0), ("T1 build", plan.builds), ("T1 test", plan.tests)):
            for check_id in ids:
                why = "; ".join(plan.reasons.get(check_id, []))
                click.echo(f"  {label:<9}{check_id:<24}{why}")
        for note in plan.notes:
            click.echo(f"  note     {note}")
        for path in plan.unmapped:
            click.echo(f"  WARNING  {path} matches no rule in adapter_star.RULES")
        if not plan.t1():
            click.echo("  (no build or test needed)")
        return

    results = runner.run_plan(plan, root, base_ref, tiers, allow_skips=allow_skips, say=_say)
    if as_json:
        click.echo(json.dumps([r.__dict__ for r in results]))
    expected = ([*plan.t0] if "t0" in tiers else []) + (plan.t1() if "t1" in tiers else [])
    sys.exit(0 if len(results) == len(expected) and all(r.green for r in results) else 1)


@main.command()
@click.argument("branch")
@click.option("--no-checks", is_flag=True, help="Skip the T1 builds and tests (T0 still runs).")
@click.option("--dry-run", is_flag=True, help="Merge and check in the throwaway worktree, publish nothing.")
@click.option("--worktree", type=click.Path(exists=True, file_okay=False, path_type=Path), default=Path.cwd)
def land(branch: str, no_checks: bool, dry_run: bool, worktree: Path) -> None:
    """Land a finished BRANCH on develop from a throwaway worktree, never touching the main checkout."""
    from . import land as land_mod

    try:
        done = land_mod.land(gitutil.repo_root(worktree), config_mod.load(), branch, run_checks=not no_checks,
                             dry_run=dry_run, say=_say)
    except (land_mod.LandError, RuntimeError) as exc:
        raise click.ClickException(str(exc)) from exc
    for note in done.notes:
        click.echo(note)


@main.command()
@click.option("--worktree", type=click.Path(exists=True, file_okay=False, path_type=Path), default=Path.cwd)
def doctor(worktree: Path) -> None:
    """Check the owner's prerequisites and the tools the pipeline needs."""
    findings = doctor_mod.run(gitutil.repo_root(worktree))
    marks = {"ok": "ok  ", "warn": "warn", "fail": "FAIL"}
    for f in findings:
        click.echo(f"{marks[f.level]}  {f.name:<32}{f.detail}")
    sys.exit(doctor_mod.exit_code(findings))


@main.group()
def gh() -> None:
    """GitHub setup."""


@gh.command("setup")
def gh_setup() -> None:
    """Create the pipeline's labels (idempotent)."""
    from .github import GitHub, GitHubError

    try:
        created, present = GitHub(config_mod.load()).ensure_labels()
    except GitHubError as exc:
        raise click.ClickException(str(exc)) from exc
    click.echo(f"created {len(created)} label(s)" + (": " + ", ".join(created) if created else ""))
    click.echo(f"{len(present)} already present")


@main.group()
def ticket() -> None:
    """File and check pipeline tickets."""


def _read_body(body_file: Path) -> str:
    return sys.stdin.read() if str(body_file) == "-" else body_file.read_text()


@ticket.command("lint")
@click.argument("file", type=click.Path(path_type=Path))
def ticket_lint(file: Path) -> None:
    """Check a ticket body against plan §6.3 (FILE may be - for stdin)."""
    from . import tickets

    result = tickets.lint(_read_body(file), allow_fable=config_mod.load().allow_fable)
    for message in result.errors:
        click.echo(f"error    {message}")
    for message in result.warnings:
        click.echo(f"warning  {message}")
    if result.ok:
        click.echo("ok")
    sys.exit(0 if result.ok else 1)


@ticket.command("new")
@click.option("--title", required=True)
@click.option("--body-file", required=True, type=click.Path(path_type=Path), help="Ticket body; - for stdin.")
@click.option("--blocked-by", default="", help="Comma-separated issue numbers that must land first.")
@click.option("--priority", type=click.Choice(["p0", "p1", "p2", "p3"]), default=None)
@click.option("--propose", is_flag=True, help="File it for the owner to approve (starpipe approve) instead of running it.")
@click.option("--by", default=None, help="Who is filing (default: $STARPIPE_AGENT, else 'interactive').")
@click.option("--force", is_flag=True, help="File even if an open issue has a near-identical title.")
def ticket_new(title: str, body_file: Path, blocked_by: str, priority: str | None, propose: bool, by: str | None,
               force: bool) -> None:
    """Lint, file, label and link a ticket; prints its number and URL."""
    from . import tickets
    from .github import GitHub

    try:
        blockers = [int(n.lstrip("#")) for n in blocked_by.split(",") if n.strip()]
    except ValueError as exc:
        raise click.BadParameter("expected numbers like 41,42", param_hint="--blocked-by") from exc
    cfg = config_mod.load()
    try:
        number = tickets.file_ticket(GitHub(cfg), title, _read_body(body_file), blockers, priority, propose=propose,
                                     by=by or os.environ.get("STARPIPE_AGENT") or "interactive", force=force,
                                     max_open=cfg.max_open_tickets, max_proposed=cfg.max_proposed,
                                     allow_fable=cfg.allow_fable)
    except tickets.FilingError as exc:
        raise click.ClickException(str(exc)) from exc
    click.echo(f"#{number} https://github.com/{cfg.owner}/{cfg.repo}/issues/{number}" + (" (proposed)" if propose else ""))


def _num(value: str) -> int:
    return int(value.lstrip("#"))


@main.command()
def proposals() -> None:
    """The tickets waiting for the owner's approval, and who filed each."""
    from . import tickets
    from .github import GitHub, GitHubError

    try:
        found = tickets.proposals(GitHub(config_mod.load()))
    except GitHubError as exc:
        raise click.ClickException(str(exc)) from exc
    for p in found:
        who = p.by or (f"@{p.author}" if p.author else "unknown")
        click.echo(f"#{p.number:<5} {p.title[:70]:<70}  by {who}")
    if not found:
        click.echo("no proposals waiting")


@main.command()
@click.argument("numbers", nargs=-1, required=True, type=_num)
@click.option("--priority", type=click.Choice(["p0", "p1", "p2", "p3"]), default=None)
def approve(numbers: tuple[int, ...], priority: str | None) -> None:
    """Approve proposed tickets: they join the pipeline's queue."""
    from . import tickets
    from .github import GitHub

    cfg = config_mod.load()
    for n in numbers:
        try:
            tickets.approve(GitHub(cfg), n, priority, cfg.max_open_tickets)
        except tickets.FilingError as exc:
            raise click.ClickException(str(exc)) from exc
        click.echo(f"#{n} approved")


@main.command()
@click.argument("number", type=_num)
@click.argument("reason", required=False, default="")
def reject(number: int, reason: str) -> None:
    """Turn a proposal down: comment, close as not planned."""
    from . import tickets
    from .github import GitHub

    try:
        tickets.reject(GitHub(config_mod.load()), number, reason)
    except tickets.FilingError as exc:
        raise click.ClickException(str(exc)) from exc
    click.echo(f"#{number} rejected")


def _client() -> Any:
    from . import client as client_mod

    return client_mod.Client(config_mod.load())


def _post(path: str, body: dict[str, object] | None = None) -> None:
    from . import client as client_mod

    try:
        res = _client().call("POST", path, body or {})
    except (client_mod.DaemonDown, RuntimeError) as exc:
        raise click.ClickException(str(exc)) from exc
    result: object = cast("dict[str, object]", res).get("result") if isinstance(res, dict) else None
    click.echo(result if isinstance(result, str) else "ok")


def _span(seconds: float) -> str:
    return f"{int(seconds // 60)}m" if seconds >= 60 else f"{int(seconds)}s"


def landing_lines(landing: dict[str, Any]) -> list[str]:
    """The landing train's lines for `status`: every active batch, then the last abandoned one. The daemon computed all of it."""
    lines: list[str] = []
    if batches := landing.get("batches") or ([landing["batch"]] if landing.get("batch") else []):
        for b in batches:
            members = " ".join(f"#{n}" for n in b["members"])
            lines.append(f"batch {b['number']}: {b['phase']}{' ' + b['ci'] if b.get('ci') else ''} · age {_span(b['age_s'])}" + (f" · {members}" if members else "")
                         + (" · SLOW" if b.get("slow") else ""))
    elif landing.get("next_batch_in_s") is not None:
        lines.append(f"no batch yet: the next one starts in {landing['next_batch_in_s']}s")
    if a := landing.get("last_abandoned"):
        lines.append(f"batch {a['number']} {'failed' if a['state'] == 'failed' else 'abandoned'} {_span(a['ago_s'])} ago: {a['reason']}")
    return lines


def usage_lines(data: dict[str, Any]) -> list[str]:
    """The usage-limit pause (with its reset time and window), usage-credit support, and credit spend, for `status`."""
    lines: list[str] = []
    if data.get("usage_pause_until"):
        window = f" ({data['usage_pause_window']} window)" if data.get("usage_pause_window") else ""
        lines.append(f"usage limit: model stages wait until {time.ctime(float(data['usage_pause_until']))}{window}")
    support = data.get("credit_support") or "unknown"
    lines.append(f"usage credits: {support}" + (", exhausted" if data.get("credit_exhausted") else ""))
    if use := data.get("credit_use"):
        amount = f", {use['amount'] * 100:.0f}% of the credit limit" if isinstance(use.get("amount"), (int, float)) else ""
        lines.append(f"credits in use since {time.ctime(float(use['since']))}{amount}")
    return lines


def update_hold_line(hold: dict[str, Any] | None) -> str | None:
    """The `status` line for a self-update that is holding new work, or None when nothing is held."""
    if not hold:
        return None
    waiting = " ".join(f"#{n}" for n in hold.get("waiting_on", []))
    return (f"self-update to {hold['sha'][:8]} pending: holding new work"
            + (f", waiting on {waiting}" if waiting else "") + f", swaps in {_span(hold['left_s'])}")


@main.command()
@click.option("--json", "as_json", is_flag=True)
def status(as_json: bool) -> None:
    """Daemon health, the heavy lock, and the tickets with what each is doing."""
    from . import client as client_mod

    data: dict[str, Any]
    try:
        data = _client().call("GET", "/v1/status")
    except client_mod.DaemonDown as exc:
        data = client_mod.offline_status()
        click.echo(f"daemon down ({exc}); showing the database", err=True)
    if as_json:
        click.echo(json.dumps(data))
        return
    if data.get("daemon"):
        d = data["daemon"]
        click.echo(f"daemon up, pid {d['pid']}" + (f"  last error: {d['error']}" if d.get("error") else ""))
    res = data.get("resources")
    if res:
        click.echo(f"model sessions {res['llm_active']} (limit is MASON's)"
                   + (f" · new sessions wait: {res['waiting']}" if res.get("waiting") else ""))
    if data.get("pause"):
        click.echo(f"PAUSED: {data['pause']}")
    for line in usage_lines(data):
        click.echo(line)
    update: dict[str, Any] = data.get("self_update") or {}
    if line := update_hold_line(update.get("hold")):
        click.echo(line)
    for line in landing_lines(data.get("landing") or {}):
        click.echo(line)
    for alert in data.get("alerts", []):
        click.echo(f"ALERT {alert['key']}: {alert['text']}")
    heavy_state: dict[str, Any] = data.get("heavy") or {}
    for h in heavy_state.get("holders", []):
        click.echo(f"heavy lock: {h['ticket'] or 'interactive'}  {h['cmd']}")
    for i, w in enumerate(heavy_state.get("queue", []), 1):
        click.echo(f"  queued {i}: p{w['priority']} {w['ticket'] or 'interactive'}  {w['cmd']}")
    for t in data["tickets"]:
        click.echo(f"#{t['number']:<5} p{t['priority']}  {t['title'][:48]:<48}  {t['activity']}")
    if not data["tickets"]:
        click.echo("no tickets in flight")
    if data.get("gherkin_nightly"):
        click.echo(data["gherkin_nightly"]["line"])


@main.command()
@click.argument("number", type=_num)
@click.option("--json", "as_json", is_flag=True)
def show(number: int, as_json: bool) -> None:
    """A ticket's plan, stages with times, checks and question."""
    from . import client as client_mod

    try:
        t = _client().call("GET", f"/v1/tickets/{number}")
    except (client_mod.DaemonDown, RuntimeError) as exc:
        raise click.ClickException(str(exc)) from exc
    if as_json:
        click.echo(json.dumps(t))
        return
    click.echo(f"#{t['number']} {t['title']}  [{t['state']}]  {t['activity']}")
    if t.get("branch"):
        click.echo(f"branch {t['branch']}")
    if t.get("plan"):
        click.echo(f"plan: {t['plan']['summary']}")
    for s in t["stages"]:
        took = (s["ended"] or time.time()) - s["started"]
        wait = f" (+{s['lock_wait_s'] / 60:.0f}m lock wait)" if s["lock_wait_s"] >= 60 else ""
        click.echo(f"  {s['stage']:<8} attempt {s['attempt']}  {s['model']:<6} {took / 60:5.1f}m{wait}  {s['outcome'] or 'running'}")
    for c in t["checks"][-8:]:
        click.echo(f"  check {c['check_id']:<22}{c['result']}")
    if t.get("held_retry"):
        click.echo(t["held_retry"])
    if t.get("question"):
        click.echo(f"question: {t['question']['text']}")


@main.command()
@click.argument("number", type=_num)
@click.argument("text")
def answer(number: int, text: str) -> None:
    """Answer a ticket's open question (same effect as an owner comment on the issue)."""
    _post(f"/v1/tickets/{number}/answer", {"text": text})


@main.command()
@click.argument("number", type=_num)
@click.argument("stage", required=False, default="explore")
@click.option("--when-unblocked", is_flag=True,
              help="If the ticket has open blockers, hold the retry until the last one has landed or closed.")
def retry(number: int, stage: str, when_unblocked: bool) -> None:
    """Re-run from a stage, keeping the branch and plan."""
    _post(f"/v1/tickets/{number}/retry", {"stage": stage, **({"when_unblocked": True} if when_unblocked else {})})


def _open_pipeline_issue(gh: Any, number: int) -> dict[str, Any]:
    from .github import GitHubError

    try:
        issue = gh.issue(number)
    except GitHubError as exc:
        raise click.ClickException(str(exc)) from exc
    if issue.get("state") != "open" or "pipeline" not in {lab["name"] for lab in issue.get("labels", [])}:
        raise click.ClickException(f"#{number} is not an open pipeline-labelled issue")
    return issue


@main.command()
@click.argument("number", type=_num)
@click.argument("blockers")
def block(number: int, blockers: str) -> None:
    """Make an existing ticket (any state) blocked by BLOCKERS (comma-separated issue numbers)."""
    from .github import GitHub, GitHubError

    try:
        wanted = [int(b.lstrip("#")) for b in blockers.split(",") if b.strip()]
    except ValueError as exc:
        raise click.BadParameter("expected numbers like 41,42", param_hint="BLOCKERS") from exc
    if not wanted:
        raise click.BadParameter("name at least one issue", param_hint="BLOCKERS")
    gh = GitHub(config_mod.load())
    _open_pipeline_issue(gh, number)
    try:
        have = set(gh.blocked_by(number))
        for b in wanted:
            if b == number:
                raise click.ClickException(f"#{number} cannot block itself")
            if number in gh.blocked_by(b):
                raise click.ClickException(f"#{b} is already blocked by #{number}: that would be a cycle")
        for b in wanted:
            if b not in have:
                gh.block(number, b)
            click.echo(f"#{number} blocked by #{b}")
    except GitHubError as exc:
        raise click.ClickException(str(exc)) from exc


@main.command()
@click.argument("number", type=_num)
@click.argument("blocker", type=_num)
def unblock(number: int, blocker: int) -> None:
    """Remove the link that makes ticket NUMBER wait for BLOCKER."""
    from .github import GitHub, GitHubError

    gh = GitHub(config_mod.load())
    _open_pipeline_issue(gh, number)
    try:
        if blocker not in gh.blocked_by(number):
            raise click.ClickException(f"#{number} is not blocked by #{blocker}")
        gh.unblock(number, blocker)
    except GitHubError as exc:
        raise click.ClickException(str(exc)) from exc
    click.echo(f"#{number} no longer blocked by #{blocker}")


@main.command()
def limits() -> None:
    """Show the model-session count: the limit is MASON's, not starpipe's."""
    from . import client as client_mod

    try:
        res = _client().call("GET", "/v1/limits")
    except (client_mod.DaemonDown, RuntimeError) as exc:
        raise click.ClickException(str(exc)) from exc
    click.echo(f"model sessions {res['llm_active']} open (llm:claude is shared with MASON's own sessions)\n"
               "the limit is MASON's: change it with `mason resources limit llm:claude N`"
               + (f"\nnew sessions wait: {res['waiting']}" if res.get("waiting") else ""))


@main.command()
@click.argument("numbers", nargs=-1, required=True, type=_num)
def requeue(numbers: tuple[int, ...]) -> None:
    """Move tickets from their own PR and CI onto the landing train (their PRs are closed; the next batch carries them)."""
    for n in numbers:
        _post(f"/v1/tickets/{n}/requeue", {})


@main.command()
@click.argument("number", type=_num)
@click.argument("reason", required=False, default="")
def cancel(number: int, reason: str) -> None:
    """Stop the ticket and keep its branch."""
    _post(f"/v1/tickets/{number}/cancel", {"reason": reason})


@main.command("allow-opus")
@click.argument("number", type=_num)
def allow_opus(number: int) -> None:
    """Let a ticket's own `model_<stage>: opus` choices apply (opus is otherwise never used)."""
    _post(f"/v1/tickets/{number}/allow-opus", {})


@main.command("skip-features")
@click.argument("number", type=_num)
def skip_features(number: int) -> None:
    """Don't run this ticket's Gherkin features in the batch it lands in (its CI still runs). Needs a ticket in ready, ci or landing."""
    _post(f"/v1/tickets/{number}/skip-features", {})


@main.command()
@click.argument("number", type=_num)
@click.argument("priority", type=click.Choice(["p0", "p1", "p2", "p3"]))
def prio(number: int, priority: str) -> None:
    """Change a ticket's priority (rewrites the label)."""
    _post(f"/v1/tickets/{number}/prio", {"priority": int(priority[1])})


@main.command()
@click.argument("scope", type=click.Choice(["all", "claims", "landing"]), default="all")
def pause(scope: str) -> None:
    """Hold work: all, claims (no new tickets) or landing."""
    _post("/v1/pause", {"scope": scope})


@main.command()
def resume() -> None:
    """Release a pause."""
    _post("/v1/resume")


@main.command()
@click.argument("number", type=_num)
@click.argument("stage", required=False)
@click.option("-n", "lines", default=40, show_default=True)
def logs(number: int, stage: str | None, lines: int) -> None:
    """Tail a ticket's stage transcripts."""
    folder = config_mod.home() / "tickets" / str(number) / "transcripts"
    files = sorted(folder.glob(f"{stage or '*'}-*.jsonl"), key=lambda f: f.stat().st_mtime)
    if not files:
        raise click.ClickException(f"no transcripts under {folder}")
    for line in files[-1].read_text().splitlines()[-lines:]:
        row = json.loads(line)
        click.echo(f"{time.strftime('%H:%M:%S', time.localtime(row['t']))} {row['type']:<18} {row['repr'][:200]}")


@main.group()
def gherkin() -> None:
    """The nightly dispatch of the full Gherkin matrix on GitHub (not the local T4 nightly)."""


@gherkin.command("run")
@click.option("--force", is_flag=True, help="Skip the change gate and the tip-already-tested check (never the in-flight check).")
def gherkin_run(force: bool) -> None:
    """Make the nightly's decision now, and dispatch a full run on the base branch if it says so."""
    from . import client as client_mod

    try:
        d = _client().call("POST", "/v1/gherkin/run", {"force": force})
    except (client_mod.DaemonDown, RuntimeError) as exc:
        raise click.ClickException(str(exc)) from exc
    click.echo(f"{d['action']}: {d['reason']}" + (f" (run {d['run_id']})" if d.get("run_id") is not None else ""))
    if d["action"] == "error":
        raise SystemExit(1)


@main.group()
def nightly() -> None:
    """The nightly run (T4): every local suite and the Gherkin features on origin/develop."""


@nightly.command("run")
@click.option("--ref", default=None, help="A ref to test instead of origin/develop (a scratch branch with a planted red).")
@click.option("--suite", "suites", multiple=True, help="Only checks with this id or id prefix, e.g. test:logging or gherkin:cli/")
@click.option("--ui/--no-ui", default=False, help="Also the mac gui @ui features (needs UI automation and the display).")
@click.option("--no-file", is_flag=True, help="Do not file tickets for new reds; say what would be filed.")
def nightly_run(ref: str | None, suites: tuple[str, ...], ui: bool, no_file: bool) -> None:
    """Start a nightly in the daemon now (it runs in the background; see `nightly status`)."""
    _post("/v1/nightly/run", {"ref": ref, "suites": list(suites), "ui": ui, "file_tickets": not no_file})


@nightly.command("status")
@click.option("--json", "as_json", is_flag=True)
def nightly_status(as_json: bool) -> None:
    """The latest nightly: per-check status and time."""
    from . import client as client_mod

    try:
        run = _client().call("GET", "/v1/nightly")
    except client_mod.DaemonDown as exc:
        raise click.ClickException(str(exc)) from exc
    if as_json or not run:
        click.echo(json.dumps(run) if as_json else "no nightly has run")
        return
    state = "running" if run["ended"] is None else run["status"]
    click.echo(f"nightly #{run['id']} {run['ref']} {run['sha'][:10]}  {state}")
    for r in run["results"]:
        mark = "ok  " if r["status"] == "pass" else "RED "
        counts = f"{r['executed']} tests" if r["executed"] else ""
        click.echo(f"  {mark}{r['check_id']:<44}{r['seconds'] / 60:7.1f} min  {counts}  {'' if r['status'] == 'pass' else r['status']}")
    for key in ("new_reds", "filed"):
        if run["summary"].get(key):
            click.echo(f"{key}: " + ", ".join(run["summary"][key]))


@main.command()
@click.option("--days", default=7, show_default=True)
def digest(days: int) -> None:
    """The weekly report: landed tickets, interventions, park reasons, lock use. Reads the database, read-only."""
    from . import digest as digest_mod
    from .checks import ledger
    from .db import Database, db_path

    if not db_path().exists():
        raise click.ClickException("no database yet: the daemon has never run")
    click.echo(digest_mod.build(Database(read_only=True), time.time(), days, ledger.ledger_path()).render())


@main.group()
def daemon() -> None:
    """The starpiped process."""


@daemon.command("run")
def daemon_run() -> None:
    """Run the daemon in the foreground (launchd runs this)."""
    import asyncio
    import logging

    from . import daemon as daemon_mod
    from . import selfupdate

    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
    selfupdate.record_start()
    cur = selfupdate.link("current")
    logging.getLogger("starpipe.daemon").info("daemon start: runtime %s sha %s, %d start(s) since the last switch",
                                              cur.name if cur else None, (selfupdate.runtime_sha(cur) or "?")[:12] if cur else None,
                                              selfupdate.starts_since_switch())
    if selfupdate.crash_loop():  # the runtime we switched to does not stay up: go back, and say so
        marker = selfupdate.runtime_root() / "switched_at"
        logging.getLogger("starpipe.daemon").warning(
            "crash loop: %d starts since the switch at %s (window %.0fs); rolling back", selfupdate.starts_since_switch(),
            marker.read_text() if marker.exists() else "?", selfupdate.CRASH_WINDOW_S)
        try:
            name = selfupdate.rollback(_plist_path())
        except (RuntimeError, OSError) as exc:
            logging.getLogger("starpipe.daemon").error("rollback failed: %s", exc)
            sys.exit(1)
        from .db import Database
        from .notify import Notifier

        Notifier(Database()).alert("runtime-rollback", None, f"the new runtime kept crashing: rolled back to {name}")
        sys.exit(1)
    _hold_off_idle_sleep()
    asyncio.run(daemon_mod.build(config_mod.load()).run())


def _hold_off_idle_sleep() -> None:
    """Keep the Mac from idle-sleeping while the daemon lives (display sleep is unaffected, and harmless to it).

    `caffeinate -w` exits by itself when this process does, so a crash or restart never leaves an assertion behind. It sits here
    rather than in front of the shim in the plist because `selfupdate.repoint` owns ProgramArguments[0]."""
    with contextlib.suppress(OSError):  # no caffeinate off macOS: nothing to hold off
        subprocess.Popen(["caffeinate", "-i", "-w", str(os.getpid())], stdin=subprocess.DEVNULL,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


@daemon.command("self-test")
def daemon_self_test() -> None:
    """Check this runtime can run the daemon: every module imports, config and database open, the SDK and prompts are there."""
    from . import selfupdate

    problems = selfupdate.self_test_in_process()
    for p in problems:
        click.echo(f"PROBLEM  {p}")
    click.echo("ok" if not problems else f"{len(problems)} problem(s)")
    sys.exit(1 if problems else 0)


LABEL = "com.brianm998.starpiped"


def _plist_path() -> Path:
    return Path.home() / "Library" / "LaunchAgents" / f"{LABEL}.plist"


@daemon.command("install")
def daemon_install() -> None:
    """Pin a runtime at origin/<base branch>, write the launchd agent to run it, and load it (KeepAlive, starts at login).

    The daemon never runs from the main checkout (the owner's working tree): it runs from `~/.star-pipeline/runtime/current`, a
    copy of pipeline/ at one commit, and updates itself when origin/develop has newer pipeline code. An existing `current` is
    kept. The checkout is only read."""
    from . import daemon as daemon_mod
    from . import selfupdate

    cfg = config_mod.load()
    checkout = daemon_mod.checkout_root(cfg, Path.cwd())
    if selfupdate.link("current") is None:
        try:
            sha = selfupdate.fetch_target(checkout, cfg)
            rt = selfupdate.build(checkout, sha, selfupdate.real_sync)
        except (RuntimeError, OSError, subprocess.SubprocessError) as exc:
            raise click.ClickException(f"could not build the runtime at origin/{cfg.base_branch}: {exc}") from exc
    else:
        rt = None
    template = (Path(__file__).resolve().parents[2] / "launchd" / f"{LABEL}.plist.in").read_text()
    out = (template.replace("@SHIM@", str(selfupdate.current_shim())).replace("@CHECKOUT@", str(checkout))
           .replace("@HOME@", str(config_mod.home())).replace("@PATH@", os.environ.get("PATH", "/usr/bin:/bin")))
    plistlib.loads(out.encode())  # refuse to write a malformed agent
    (config_mod.home() / "logs").mkdir(parents=True, exist_ok=True)
    _plist_path().parent.mkdir(parents=True, exist_ok=True)
    _plist_path().write_text(out)
    if rt is not None:
        selfupdate.switch(rt, _plist_path(), restart=False, reason="install")
    selfupdate.real_launchctl(["bootstrap", f"gui/{os.getuid()}", str(_plist_path())])
    click.echo(f"installed {_plist_path()}")


@daemon.command("uninstall")
def daemon_uninstall() -> None:
    """Unload and remove the launchd agent."""
    subprocess.run(["launchctl", "bootout", f"gui/{os.getuid()}/{LABEL}"], check=False)
    _plist_path().unlink(missing_ok=True)
    click.echo("uninstalled")


@daemon.command("start")
def daemon_start() -> None:
    """Start the launchd agent."""
    subprocess.run(["launchctl", "kickstart", f"gui/{os.getuid()}/{LABEL}"], check=False)


@daemon.command("stop")
def daemon_stop() -> None:
    """Stop the daemon (SIGTERM to the pid the API reports); launchd restarts it unless uninstalled."""
    from . import client as client_mod

    try:
        pid = int(_client().call("GET", "/v1/status")["daemon"]["pid"])
    except (client_mod.DaemonDown, KeyError, TypeError) as exc:
        raise click.ClickException("the daemon is not running") from exc
    os.kill(pid, signal.SIGTERM)
    click.echo(f"sent SIGTERM to {pid}")


@main.command("self-update")
@click.option("--ref", default=None, help="What to build the runtime from (default origin/<base branch>).")
@click.option("--now", is_flag=True, help="Switch even if stage sessions are running (they resume from their recorded ids).")
@click.option("--dry-run", is_flag=True, help="Build and self-test the new runtime, but do not switch.")
@click.option("--rollback", "do_rollback", is_flag=True, help="Go back to the previous runtime.")
@click.option("--wait-minutes", default=60, show_default=True, help="How long to wait for the sessions to finish.")
def self_update(ref: str | None, now: bool, dry_run: bool, do_rollback: bool, wait_minutes: int) -> None:
    """Pin the daemon to a copy of pipeline/ at one commit, so a moving checkout cannot change it underneath (plan §14.4)."""
    from . import client as client_mod
    from . import daemon as daemon_mod
    from . import gitutil, selfupdate

    if do_rollback:
        try:
            click.echo(f"rolled back to {selfupdate.rollback(_plist_path())}")
        except RuntimeError as exc:
            raise click.ClickException(str(exc)) from exc
        return
    cfg = config_mod.load()
    repo = daemon_mod.checkout_root(cfg, Path.cwd())
    if ref is None:
        ref = f"origin/{cfg.base_branch}"
        gitutil.remote_fetch(repo, cfg.owner, cfg.repo, cfg.base_branch)

    def sessions() -> int:
        try:
            return int(client_mod.Client(cfg).call("GET", "/v1/runtime")["sessions"])
        except client_mod.DaemonDown:
            return 0

    try:
        report = selfupdate.update(repo, ref, _plist_path(), sessions=sessions, wait_s=wait_minutes * 60.0, now=now, dry_run=dry_run)
    except (RuntimeError, OSError) as exc:
        raise click.ClickException(str(exc)) from exc
    click.echo(f"{report.sha[:12]}: {report.detail}")
    sys.exit(0 if (report.switched or (dry_run and report.tested) or report.detail.startswith("already")) else 1)


@main.command()
def runtime() -> None:
    """Which pinned runtime the daemon runs, and which one is kept for rollback."""
    from . import selfupdate

    for name in ("current", "previous"):
        rt = selfupdate.link(name)
        click.echo(f"{name:<9}{rt.name if rt else '-'}" + (f"  ({rt})" if rt else ""))
    if selfupdate.link("current") is None:
        click.echo("the daemon runs from the checkout; `starpipe self-update` pins it")


if __name__ == "__main__":  # pragma: no cover
    main(prog_name="starpipe")
