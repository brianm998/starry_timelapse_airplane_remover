# 1711 — test-horizon_test_bench goes silent after "Build complete!"

Task #1959 (filed by #1762, runs 10490, 10496, 10502).

## Status: cause not proven

The develop step cannot run the suite (`run_check` selects no suite for a task branch, `swift test` is
refused in the shell), so no `sample` stack of a stuck process was taken. Environment check from this
task's worktree: `/usr/bin/pgrep -x syspolicyd` returned a pid (259), so syspolicyd was up now. For the
three #1762 runs themselves no logs were available to this step, so syspolicyd, a /Volumes/sp stall,
state T and a thermal hold are neither confirmed nor ruled out for them.

## What the code shows

Task #1762 changed only corpus data, which no bench test reads. The one test that spawns a child process is
`testCodeFingerprintTracksUncommittedChange`, via `EvalCache.codeFingerprint`'s `git()` helper. It ran
`/usr/bin/env git` (PATH lookup, MacPorts before /usr/bin), inherited stdin, and had no deadline. A git that
blocks (a first-run syspolicy check, a stalled disk, a prompt) would block the whole xctest process with no
output and no CPU, which is the reported symptom.

## Change

`git()` now runs `/usr/bin/git` by absolute path, with stdin on /dev/null, `GIT_TERMINAL_PROMPT=0`, and a
60 s deadline after which the process is terminated and the fingerprint is nil (cache off, as for any git
failure). A hang there can no longer outlast the deadline.

## If it hangs again

Run `/usr/bin/sample <pid> 5` on the xctest child and on `swift test`. A stack in dyld or syspolicy means
environmental (syspolicyd crash loop: wait it out); a stack in a test names the test.
`scripts/exit/s1721.sh` runs the suite and requires `Executed N tests` with N >= 48 and 0 failures.
