# 4346: who has a sequence is an OS file lock

Each process writes the whole `config.json` on every change and a finished run empties the temp folder, so two on one
sequence overwrite and delete each other's work.

- Each owner holds an exclusive lock (`flock`, or an unshared handle on Windows) on `<temp folder>/owners/<uuid>.lock`,
  with `<uuid>.json` beside it naming the client. The system drops the lock when the process dies, so there is no pid
  check and no heartbeat (`RunMarkerStore.processIsAlive` always says yes on Windows), and a crash needs no manual fix:
  the next claim removes what can be locked.
- What is owned is the working (temp) folder. Two settings that give one image folder two working folders (different
  output folders) are not refused, and share no files but the images, which star only reads.
- A second open is refused: cli exit 1 (no flag to override; close the other one), apps an alert with Open Anyway, since
  no lock may shut a user out of their work. Cleanup refuses while any other owner lives, opened anyway or not.
- Where no lock can be had (unwritable folder, a volume without file locks) star warns and goes on.
- Two computers sharing a network folder: the second is refused only if the share enforces locks between them; where it
  does not, both go on as before.
