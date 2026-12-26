#!/usr/bin/env python3
"""Validates gherkin/quarantine.json against gherkin/generated/features-<client>.json.

usage: check-quarantine.py [quarantine.json] [generated dir] [--today YYYY-MM-DD] [--fail-expired]

Exit 1 on an unknown feature, a missing reason, a ticket that is neither a positive integer nor "needed", a bad kind, a bad os
or a bad date.
Prints one ::warning:: per "ticket": "needed" entry.

An entry expires two ways: it still says "needed" more than 7 days after "since", or it is more than 30 days past "since" (or past
"renewed", when it has one).  An expired entry is a ::warning::, and with --fail-expired (the full Gherkin run only, so that the
calendar cannot turn an unrelated change red) an ::error:: and exit 1.
"""
import argparse
import datetime
import json
import os
import sys

CLIENTS = ("mac-gui", "desktop", "cli")
OSES = {"linux", "windows", "macos"}
KINDS = {"product", "harness", "unknown"}
TICKET_DAYS = 7
EXPIRY_DAYS = 30


def parse_date(value):
    """The date of a "YYYY-MM-DD" string, None for anything else."""
    try:
        date = datetime.date.fromisoformat(value)
    except (TypeError, ValueError):
        return None
    return date if date.isoformat() == value else None


def check(quarantine, generated, today):
    """(errors, warnings, expired): `expired` are the entries that are past a deadline on `today`."""
    errors, warnings, expired = [], [], []
    for client, entries in quarantine.items():
        if client not in CLIENTS:
            errors.append(f"unknown client {client!r}")
            continue
        with open(os.path.join(generated, f"features-{client}.json")) as fh:
            known = set(json.load(fh))
        for name, e in entries.items():
            at = f"{client}/{name}"
            if name not in known:
                errors.append(f"{at}: not a feature of {client}")
            if not isinstance(e, dict):
                errors.append(f"{at}: entry is not an object")
                continue
            if not isinstance(e.get("reason"), str) or not e["reason"].strip():
                errors.append(f"{at}: missing reason")
            t = e.get("ticket")
            if t != "needed" and not (isinstance(t, int) and not isinstance(t, bool) and t > 0):
                errors.append(f"{at}: ticket must be a positive integer or \"needed\", not {t!r}")
            if t == "needed":
                warnings.append(f"{at}: quarantined ({e.get('kind', '?')}) with no ticket yet: {e.get('reason', '')}")
            if e.get("kind") not in KINDS:
                errors.append(f"{at}: kind must be one of {sorted(KINDS)}")
            oses = e.get("os", sorted(OSES))
            if not isinstance(oses, list) or not oses or not set(oses) <= OSES:
                errors.append(f"{at}: os must be a non-empty list of {sorted(OSES)}")
            if "since" not in e:
                errors.append(f"{at}: missing since")
                continue
            dates = {}
            for key in ("since", "renewed"):
                if key not in e:
                    continue
                dates[key] = parse_date(e[key])
                if dates[key] is None:
                    errors.append(f"{at}: {key} must be a YYYY-MM-DD date, not {e[key]!r}")
                elif dates[key] > today:
                    errors.append(f"{at}: {key} {e[key]} is after today ({today})")
            if None in dates.values():
                continue
            age = (today - dates["since"]).days
            if t == "needed" and age > TICKET_DAYS:
                expired.append(f"{at}: no ticket after {age} days (limit {TICKET_DAYS}): file it and write its id in \"ticket\"")
            unrenewed = (today - dates.get("renewed", dates["since"])).days
            if unrenewed > EXPIRY_DAYS:
                expired.append(f"{at}: {unrenewed} days without renewal (limit {EXPIRY_DAYS}): fix the feature and remove the entry, "
                               "or set \"renewed\" to today")
    return errors, warnings, expired


def main(argv):
    here = os.path.dirname(os.path.abspath(__file__))
    parser = argparse.ArgumentParser(prog="check-quarantine.py")
    parser.add_argument("quarantine", nargs="?", default=os.path.join(here, "quarantine.json"))
    parser.add_argument("generated", nargs="?", default=os.path.join(here, "generated"))
    parser.add_argument("--today", type=datetime.date.fromisoformat, default=datetime.datetime.now(datetime.timezone.utc).date())
    parser.add_argument("--fail-expired", action="store_true")
    args = parser.parse_args(argv[1:])
    with open(args.quarantine) as fh:
        quarantine = json.load(fh)
    errors, warnings, expired = check(quarantine, args.generated, args.today)
    if args.fail_expired:
        errors += expired
    else:
        warnings += expired
    for w in warnings:
        print(f"::warning::{w}")
    for e in errors:
        print(f"::error::gherkin/quarantine.json: {e}")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
