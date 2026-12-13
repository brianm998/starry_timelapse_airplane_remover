#!/usr/bin/env python3
"""Validates gherkin/quarantine.json against gherkin/generated/features-<client>.json.

usage: check-quarantine.py [quarantine.json] [generated dir]

Exit 1 on an unknown feature, a missing reason, a ticket that is neither a positive integer nor "needed", a bad kind or a bad os.
Prints one ::warning:: per "ticket": "needed" entry.
"""
import json
import os
import sys

CLIENTS = ("mac-gui", "desktop", "cli")
OSES = {"linux", "windows", "macos"}
KINDS = {"product", "harness", "unknown"}


def check(quarantine, generated):
    errors, warnings = [], []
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
            if "since" in e and not isinstance(e["since"], str):
                errors.append(f"{at}: since must be a string")
            elif "since" not in e:
                errors.append(f"{at}: missing since")
    return errors, warnings


def main(argv):
    here = os.path.dirname(os.path.abspath(__file__))
    qpath = argv[1] if len(argv) > 1 else os.path.join(here, "quarantine.json")
    gen = argv[2] if len(argv) > 2 else os.path.join(here, "generated")
    with open(qpath) as fh:
        quarantine = json.load(fh)
    errors, warnings = check(quarantine, gen)
    for w in warnings:
        print(f"::warning::{w}")
    for e in errors:
        print(f"::error::gherkin/quarantine.json: {e}")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
