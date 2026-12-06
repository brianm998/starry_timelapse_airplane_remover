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

## Second round: the hardening missed a call

The first fix still hung (stall, no output, 19 min). `testStarSHAIsTheCheckoutsHead` calls
`CorpusEvaluator.starSHA()`, which ran its own unbounded `/usr/bin/env git ... status` on the real task
worktree (a USB volume with symlinked artifacts), the same failure mode in a second copy of the helper.
Both callers now share `EvalCache.runGit` (absolute git, stdin /dev/null, 60 s kill), and the test's own
git helper uses `EvalCache.gitPath` with stdin on /dev/null. This is still inferred from the code, not a
`sample` stack: the shell refuses `swift test`, so the stuck process could not be sampled here.

## If it hangs again

Run `/usr/bin/sample <pid> 5` on the xctest child and on `swift test`. A stack in dyld or syspolicy means
environmental (syspolicyd crash loop: wait it out); a stack in a test names the test.
`scripts/exit/s1721.sh` runs the suite and requires `Executed N tests` with N >= 48 and 0 failures.

## Result

With both git calls bounded (commit 66646c429), test step run 10605 recorded `test-horizon_test_bench`
green with proof (run 5:35 after the queue wait), where run 10600, with only `codeFingerprint` bounded, stalled
for 19 min after `Build complete!`. That fits the cause named above: an unbounded `git status` in
`CorpusEvaluator.starSHA()` on the task worktree's volume. The only red in run 10605 was `test-horizon-corpus`,
which this diff does not touch (no extension on develop provides `parser:horizon-corpus`). The owner took that
suite out of this task's required suites.

Open advice from review: if a git grandchild kept the stdout pipe open after `terminate()`, the read could
still block. Nothing has shown this, so it is left alone.
