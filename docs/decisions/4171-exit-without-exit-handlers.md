# 4171: after an orderly stop, end without running exit handlers

`exit` runs atexit handlers and static destructors while dispatch queues and the Swift concurrency pool still have threads at
work, which then use what has been destroyed. stard died of SIGSEGV inside libdispatch on Linux this way.

Rule: a path that has already stopped and drained the process (signal shutdown in `StarShutdown`, `Daemon.Shutdown`, stdin EOF in
stard) ends with `StarShutdown.quickExit`, which flushes C's stdio buffers and calls `_exit`. Anything that must survive the
process has to be written before that call; nothing may rely on an atexit handler or a destructor.

Exception: with `LLVM_PROFILE_FILE` set it calls `exit`, because a coverage build writes its profile from an exit handler
(`scripts/ci/coverage.sh`, `scripts/ci/test_impact_map.py`). Such a run keeps the old race.
