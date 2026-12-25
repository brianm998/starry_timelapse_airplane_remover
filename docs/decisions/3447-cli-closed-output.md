# The cli stops, in the orderly way, when its output is taken away

Task #3597.

- `run()` kills every ffmpeg on every exit.
- stderr lines go through `writeToStderr`, which drops what cannot be written: the raising `FileHandle.write` crashed star
  inside its first message after a terminal was closed.
- The cli ignores SIGPIPE, as stard does. That alone would let `star ... | head` run on for hours with nobody reading, so the
  cli watches a stdout *pipe* for the loss of its reader and runs the signal shutdown path (exit 141). A SIGPIPE signal source
  was not used: the signal does not say which descriptor broke, and on Linux an ignored, thread-directed SIGPIPE is discarded.
- Only stdout is watched. A broken stderr with stdout still open loses the messages and the run goes on.
- Once a shutdown is under way, `run()` waits for it to `exit` rather than cleaning up and returning first.
