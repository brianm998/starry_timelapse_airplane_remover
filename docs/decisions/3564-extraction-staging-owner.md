# 3564 — Who may remove an extraction staging folder

- A staging folder names its owner: `<pid>-<run token>-<worker>`. It is abandoned when that pid is not running, or it is
  the removing source's own. Another source in the same process keeps its folders.
- A folder in the older naming has no owner. It is abandoned unless a live, non-orphaned ffmpeg is writing into it. If
  `ps` fails it is kept. Windows has no cheap command-line listing, so there it is abandoned once unchanged for 15 minutes.
- A pid reused by another process keeps a dead star's folder until the run's cleanup removes `.extracting`.
- Pids of another machine sharing the storage cannot be checked, as with `StaleTempFiles`.
- Sharing one extraction between two stars is not attempted.
