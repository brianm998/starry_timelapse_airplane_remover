# A quit is recorded before the daemon drains

The client kills the daemon some seconds after a quit, but the daemon cleared its run marker only after draining work, so the
next launch reported the user's own quit as a crash.

- `Daemon.Shutdown`, stdin EOF and signals clear the marker and stop the ffmpeg children first, then drain (`DeliberateStop`).
- `Daemon.Shutdown` waits for the changes queued before it (decision 3424), so the dispatcher records the stop before that wait.
- A crash during the drain is still reported, from the note the signal handler leaves. A kill with no shutdown still leaves the
  marker.
- The desktop client waits 8 s before a forced kill, longer than the daemon's own 5 s. On Windows `destroy()` is a hard kill,
  so it closes stdin and waits first.

Re-rendering frames whose image is older than their decisions is a separate task.
