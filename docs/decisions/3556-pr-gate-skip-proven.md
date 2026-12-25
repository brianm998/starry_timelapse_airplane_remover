# 3556: A develop push does not repeat jobs that passed on its commit

## Context

MASON runs pr-gate on `mason/ci/<batch>` and fast-forwards develop to that commit, so the push repeated every heavy job on
the same SHA. The second macOS job often got no runner and turned develop red.

## Decision

- On a push to develop, `linux` and `macos` are each skipped only when that very job concluded `success` on the same SHA
  in an earlier successful pr-gate run of this repository, and develop holds the cache the job would save. A skipped job
  proves nothing.
- Any doubt or error runs the job. The script exits 0 with nothing proven, and stops starting API calls before the step's
  time limit. The step has no `continue-on-error`: a script that cannot run fails the run.
- pull_request and workflow_dispatch are unchanged. `static`, `desktop` and the OpenCV and ffmpeg jobs always run.
