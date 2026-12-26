# 3746: removing a frames folder two stars share

**Rule.** A staging folder under `<frames folder>/.extracting` whose owner is alive keeps the whole frames folder and every
frame in it.

- A cancelled import counts other live processes, and other sources of this process (a second daemon session).
- The cleanup after a render counts only other processes: the cli, gui and daemon ask before stopping their own running
  extraction, which would otherwise keep the frames and never be stopped. It then removes only the temp working files. Output
  frames stay as well, since a second star on the same video normally shares the output folder. The extraction's record
  stays, so the sequence still opens.
- Folders of dead owners, and folders that name no owner, do not keep anything.

**Not covered.**

- The hand-run `cleanup.sh`.
- A second star with no staging folder at that moment (between workers, or done extracting and still processing).
- A staging folder made between the check and the removal.
