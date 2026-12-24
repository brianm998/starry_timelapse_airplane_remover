# 3571: The bundled SQLite is 3.55.0

## Context

Linux and Windows build `StarCore/Sources/StarCoreSQLite`; macOS uses the system library. The copy was 3.49.1.
CVE-2025-6965 (fixed in 3.50.2) is not reachable, as star runs only its own fixed queries: this is upkeep.

## Decision

- Bundle the official amalgamation of 3.55.0 (2026-12-07), from `sqlite-amalgamation-3550000.zip` on sqlite.org.
  - SHA3-256 of `sqlite3.c`: `0ec0baba5c3f7d2a1b50193495f90d4336bf218d7d10ee29af0c7dedf16d3156`, as published in
    the 3.55.0 release notes.
  - `SQLITE_SOURCE_ID`: `2026-12-07 14:18:39 c63252be05c68d554991a6c822b67595ea358916c16f2c27d1c611000e56a985`
  - `sqlite3.h` from the same zip: SHA3-256 `f821ac60994e722952dafe717d3a6c46cb10092e4d2ae426f96b5012408dcbf2`
    (computed here; the release notes publish none for it).
- There are no local edits to carry: the old `sqlite3.c` and `sqlite3.h` were identical to the official 3.49.1.
  The target sets no compile options.
- The next update replaces both files the same way, after the same comparison.
