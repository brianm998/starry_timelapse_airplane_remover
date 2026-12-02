# Windows RENDER WEDGE false positive (#1578)

Run 46917875119 (windows-2022, autoHorizonJpeg, desktop shard 1): the #1566 watchdog halted the JVM while stard was still finishing frames
(frames 2, 10, 8, 4, 9, 6 reached their aligned state up to the end). Only the header line of the dump reached the log: `halt` ran before
Gradle's pipe delivered it.

The test "event thread in `_nDrawPicture` at every 5 s poll for 120 s" cannot tell one stuck draw from many back-to-back slow draws of a
4240x2832 preview on a contended, software-rendered runner. Not proven to be a false positive, but probable.

Change (harness only): a wedge now also requires that no `waitFor` condition ran in those 120 s (`StepWatchdog.polled`, set from `waitFor`
and `enter`). A real stuck render stops the polling, so it still ends in about 2 minutes. The wedge branch flushes stdout/stderr and sleeps 3 s
before `halt`, so the stacks survive and a recurrence can be attributed.
