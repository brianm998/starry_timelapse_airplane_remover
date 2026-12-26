# 3771: `shellOut` has a time limit

Decision: `shellOut` stops a child after 30 s by default (SIGTERM, then SIGKILL), as `FFmpegCapabilities.run` does.
Encodes pass `timeout: nil`. Probes that read or decode a whole video (`-count_packets`, `-count_frames`, the frame
time table) get `ShellOutLimit.wholeFile`: the time reading the file at 1 MB/s would take, and at least ten minutes.
After the child exits, its output is waited for at most 5 s.

Trade-off: a flat 30 s would kill the whole-file reads of a long video, which are legitimate work. The cost is that
one of those hanging on a dead volume is stopped only after that longer limit; the header probe that runs first
has the short one.

On Linux, Foundation reports a child's exit only once every holder of a descriptor the child inherited has let go of
it, grandchildren included. `shellOut` therefore also asks the system (`waitid` with `WNOWAIT`, which leaves the
reaping to Foundation), and on POSIX it reads both pipes itself with `poll`: a `readabilityHandler` there missed ends
of file, so that each call waited out the 5 s.
