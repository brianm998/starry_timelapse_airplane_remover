# 3563: Which partial downloads are swept

## Context

A quit mid-download left `<name>.download.partial` in the folder the user chose, for good.

## Decision

- A download now writes to `<name>.download.tmp.<pid>-<n>.partial`, so its writer can be checked.
- The next download into a folder first removes, from that folder only (not its subfolders), partial files untouched
  for 15 minutes: the new names whose writer is not running, and the old `<name>.download.partial` names by age alone.
- Nothing else is matched: the folder is the user's own.
- A body of unknown length must leave the 256 MB margin free at the start and at every further 100 MB.
