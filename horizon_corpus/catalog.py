#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""The corpus's catalogue: one record per submission or sample with its camera and the owner's notes (README.md in
this folder).

`<corpus>/catalog/<id>.json` is its own folder, so moving a submission to `corpus/` does not touch it, and nothing of
it reaches the public manifest. The camera is only known from a shoot name, which accepting a user upload replaces, so
a record is made as early as possible and never made again.

Standard library only; runs with macOS's /usr/bin/python3 (3.9), as drain.py does.
"""

from __future__ import annotations

import json
import os
import re
import tempfile
import unicodedata

#: The token a shoot name holds for a camera, and the camera's name.
CAMERAS = {
    "a7sii": "Sony a7S II",
    "a7riii": "Sony a7R III",
    "a7riiia": "Sony a7R IIIA",
    "a7iv": "Sony a7 IV",
    "a9": "Sony a9",
    "fx3": "Sony FX3",
    "m1x": "Olympus E-M1X",
}
SAFE_ID = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,199}$")
MAX_CAMERA = 100
MAX_NOTES = 4000


class CatalogError(Exception):
    """A value the catalogue does not take; the text is shown to the owner."""


def guess_camera(name):
    """The camera a shoot name such as `10_17_2026-a7riiia-1` holds, as a whole token between separators; None when
    it holds none. Never a guess from anything else."""
    if not isinstance(name, str):
        return None
    tokens = set(re.split(r"[^a-z0-9]+", name.lower()))
    for token in sorted(CAMERAS, key=len, reverse=True):
        if token in tokens:
            return CAMERAS[token]
    return None


def record_path(root, sid):
    return os.path.join(root, "catalog", f"{sid}.json")


def read(root, sid):
    """{camera, camera_source, notes} of `sid`; all empty when it has no record that can be read."""
    try:
        with open(record_path(root, sid), encoding="utf-8") as f:
            record = json.load(f)
    except (OSError, ValueError, RecursionError):
        record = None
    if not isinstance(record, dict):
        record = {}
    camera, source, notes = record.get("camera"), record.get("camera_source"), record.get("notes")
    return {"camera": camera if isinstance(camera, str) else None,
            "camera_source": source if source in ("name", "owner") else None,
            "notes": notes if isinstance(notes, str) else ""}


def _write(root, sid, camera, source, notes, replace):
    """Writes a record atomically. With `replace` false, a record already there is left as it is."""
    target = record_path(root, sid)
    os.makedirs(os.path.dirname(target), exist_ok=True)
    record = {"schema": 1, "id": sid, "camera": camera, "camera_source": source, "notes": notes}
    handle, scratch = tempfile.mkstemp(prefix=".catalog.", dir=os.path.dirname(target))
    try:
        with os.fdopen(handle, "w", encoding="utf-8") as f:
            os.fchmod(f.fileno(), 0o644)
            json.dump(record, f, indent=2)
            f.write("\n")
        if replace:
            os.replace(scratch, target)
            return
        try:
            os.link(scratch, target)  # fails rather than overwrite what another process just wrote
        except FileExistsError:
            pass
        except OSError:  # a filesystem without hard links
            if not os.path.lexists(target):
                os.replace(scratch, target)
    finally:
        if os.path.exists(scratch):
            os.remove(scratch)


def ensure(root, sid, folder, log):
    """Makes `sid`'s record from `folder`/submission.json when it has none. Never raises for the filesystem: a record
    that cannot be written is logged. Nothing is made while submission.json cannot be read."""
    if not SAFE_ID.match(sid) or os.path.lexists(record_path(root, sid)):
        return
    try:
        with open(os.path.join(folder, "submission.json"), encoding="utf-8") as f:
            submission = json.load(f)
    except (OSError, ValueError, RecursionError):
        return
    if not isinstance(submission, dict):
        return
    sequence = submission.get("sequence") if isinstance(submission.get("sequence"), dict) else {}
    names = (sequence.get("name"), submission.get("scene_group"), sid)
    camera = next((found for found in map(guess_camera, names) if found), None)
    try:
        _write(root, sid, camera, "name" if camera else None, "", replace=False)
    except OSError as e:
        log(f"could not write the catalogue record of {sid}: {e}")


def _checked(value, what, limit, allowed=""):
    if not isinstance(value, str):
        raise CatalogError(f"{what} is not text")
    if len(value) > limit:
        raise CatalogError(f"{what} is over {limit} characters")
    if any(unicodedata.category(c) in ("Cc", "Cs") and c not in allowed for c in value):
        raise CatalogError(f"{what} holds control characters")
    return value


def check(camera, notes):
    """(camera or None, notes) as the catalogue stores them; raises CatalogError for what it does not take."""
    if camera is not None:
        camera = _checked(camera, "the camera", MAX_CAMERA).strip() or None
    return camera, _checked("" if notes is None else notes, "the notes", MAX_NOTES, "\r\n")


def set_values(root, sid, camera, notes, confirmed=False):
    """The owner's values, already through check(). A camera that differs from the record's, or that the owner
    confirms, becomes the owner's."""
    record = read(root, sid)
    source = record["camera_source"] if camera == record["camera"] and not confirmed else "owner"
    _write(root, sid, camera, source, notes, replace=True)


def remove(root, sid, log):
    """Deletes a rejected submission's record; a failure is logged."""
    if not SAFE_ID.match(sid):
        return
    try:
        os.remove(record_path(root, sid))
    except FileNotFoundError:
        pass
    except OSError as e:
        log(f"could not delete the catalogue record of {sid}: {e}")
