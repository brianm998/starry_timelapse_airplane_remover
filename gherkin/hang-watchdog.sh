#!/usr/bin/env bash
# Prints what a wedged stard looks like into the job log, so the next intermittent hang can be root-caused (ticket #54).
#
#   gherkin/hang-watchdog.sh <quiet-seconds> [poll-seconds]
#   gherkin/hang-watchdog.sh --dump-now [why]
#
# Runs beside the desktop Gherkin features (gherkin/run-desktop-features.sh starts it when STAR_HANG_WATCHDOG_SECONDS is set).  The
# Kotlin client appends every line stard writes to stderr to <scratch>/logs/stard.log (DaemonProcess.kt), and stard's ResourceGovernor
# logs a line every 30 s, so a log that has stopped growing means stard, or the client's stderr reader, is stuck.  After <quiet-seconds>
# of that it dumps, once, and once more half that interval later (still before the test JVM's 10 minute ProgressStall ends the run, to
# show whether the stacks moved), then says nothing more about that stard.  It never kills or fails anything.
#
# A dump: ps, per-thread CPU, the file descriptors, each stard thread's kernel stack (/proc/<pid>/task/*), gdb's backtrace of every
# thread, the tail of stard.log, and a jstack of every JVM (the Gradle test worker).  Every tool is optional: a missing one is a
# one-line note.  The stacks tell the two suspects apart: threads parked in DecodedFrameStore.load / FrameSource.waitUntilAvailableBlocking
# (pool starvation) versus stard blocked in write(2) to a full stderr pipe with the client's reader thread stuck.
#
# On Windows (Git Bash: uname says MINGW/MSYS/CYGWIN) there is no pgrep, /proc or gdb, and MSYS cannot signal Windows pids.  stard.exe is
# found with powershell's Win32_Process (pid and command line, which carries `--scratch <dir>`), and the dump is Get-Process rows for
# stard/java/gradle, a table of stard's threads (state and wait reason: all in Wait/UserRequest is pool starvation or a blocked pipe,
# one spinning is not), the tail of stard.log and the same jstack of every JVM.  No native stacks of stard there.
#
# --dump-now makes one dump straight away and exits, whether or not a stard is running or its log has stopped growing: ps / the process
# table, a jstack of every JVM and, when a stard is found, its sections.  gherkin/run-desktop-features.sh calls it when one feature has
# run past STAR_FEATURE_TIMEOUT_SECONDS (ticket #415: a Windows feature went silent for two hours without stard's log going quiet, so
# the quiet-log trigger never fired).
#
# HANG_WATCHDOG_PGREP (default "-x stard") is the pgrep argument list that finds the process; the tests use it (macOS has no stard).
# HANG_WATCHDOG_OUT, when set, is a file every dump is also appended to (CI uploads it with the reports; a cancelled job's log is lost).

set -u

if [ $# -lt 1 ]; then
    echo "usage: $0 <quiet-seconds> [poll-seconds] | --dump-now [why]" >&2
    exit 2
fi
dump_now=0
why=""
if [ "$1" = "--dump-now" ]; then
    dump_now=1
    why=${2:-}
    limit=0
    poll=0
else
    limit=$1
    poll=${2:-15}
fi
pgrep_args=${HANG_WATCHDOG_PGREP:--x stard}
out=${HANG_WATCHDOG_OUT:-}
windows=0
case "$(uname -s 2>/dev/null)" in MINGW* | MSYS* | CYGWIN*) windows=1 ;; esac
second=$((limit / 2))   # the second dump comes this long after the first
[ "$second" -ge 1 ] || second=1

# Run a command with a time limit when `timeout` exists (not on macOS); a dump must not hang on the very thing that is hung.
t() {
    if command -v timeout >/dev/null 2>&1; then timeout 60 "$@"; else "$@"; fi
}

# Run a command for at most $1 seconds without needing `timeout` (macOS has none, and a jstack of a big JVM can take very long).
# The watcher's output goes to /dev/null so a leftover `sleep` cannot hold a caller's pipe open.
bounded() {
    local secs=$1 cmd watcher
    shift
    "$@" &
    cmd=$!
    { sleep "$secs"; kill -9 "$cmd" 2>/dev/null; } >/dev/null 2>&1 &
    watcher=$!
    wait "$cmd" 2>/dev/null
    kill "$watcher" 2>/dev/null
    wait "$watcher" 2>/dev/null
    return 0
}
jvm_seconds=${HANG_WATCHDOG_JVM_SECONDS:-20}   # per-JVM limit for jstack / jcmd

# A command prefix, not a function: `timeout` is an external program and cannot run a shell function.  `sudo -n` when it works
# without a password (the CI runner; ptrace and /proc/<pid>/task/*/stack need it), nothing as root or when it would ask.
priv=""
if [ "$(id -u)" -ne 0 ] && sudo -n true 2>/dev/null; then priv="sudo -n"; fi

scratch_of() {
    # `--scratch <dir>` out of the command line
    ps -ww -o args= -p "$1" 2>/dev/null | awk '{ for (i = 1; i < NF; i++) if ($i == "--scratch") { print $(i + 1); exit } }'
}

# Windows only: "<pid><TAB><command line>" of the first stard.exe, CRs removed.
windows_stard() {
    powershell -NoProfile -NonInteractive -Command \
        "Get-CimInstance Win32_Process -Filter \"Name='stard.exe'\" | ForEach-Object { \"\$(\$_.ProcessId)\`t\$(\$_.CommandLine)\" }" \
        2>/dev/null | tr -d '\r' | head -n 1
}

# Windows only: the scratch dir out of that command line, as an MSYS path.
windows_scratch() {
    local dir
    dir=$(printf '%s\n' "$1" | tr -d '"' | awk '{ for (i = 1; i < NF; i++) if ($i == "--scratch") { print $(i + 1); exit } }')
    [ -n "$dir" ] || return 0
    cygpath -u "$dir" 2>/dev/null || echo "$dir"
}

# Windows only: what is running and what each stard thread is waiting for.
windows_sections() {
    local pid=$1
    echo "--- processes (stard, java, gradle)"
    bounded 60 powershell -NoProfile -NonInteractive -Command \
        "Get-Process | Where-Object { \$_.Name -match 'stard|java|gradle' } | Format-Table Id,Name,CPU,WS,HandleCount -AutoSize | Out-String -Width 200" 2>&1 | tr -d '\r' | head -n 40
    if [ -z "$pid" ]; then echo "(no stard.exe is running)"; return 0; fi
    echo "--- threads of $pid (state, wait reason, cpu)"
    bounded 60 powershell -NoProfile -NonInteractive -Command \
        "(Get-Process -Id $pid).Threads | Format-Table Id,ThreadState,WaitReason,TotalProcessorTime -AutoSize | Out-String -Width 200" 2>&1 | tr -d '\r' | head -n 200
}

dump() {
    local pid=$1 log=$2 n=$3
    if [ "$dump_now" -eq 1 ]; then
        echo "::group::stard hang watchdog: dump now for pid ${pid:-none} ($(date -u +%H:%M:%S))${why:+: $why}"
    else
        echo "::group::stard hang watchdog: dump $n for pid $pid ($(date -u +%H:%M:%S)), $log quiet for at least $((limit + (n - 1) * second))s"
    fi
    date -u
    uptime || true
    free -m 2>/dev/null || true
    df -h . 2>/dev/null || true

    if [ "$windows" -eq 1 ]; then
        windows_sections "$pid"
    else
        linux_sections "$pid"
    fi

    if [ -n "$log" ]; then
        echo "--- tail of $log"
        tail -n 60 "$log" 2>/dev/null || echo "($log unreadable)"
    fi

    echo "--- jstack of every JVM"
    if command -v jps >/dev/null 2>&1; then
        local jp
        for jp in $(jps -q 2>/dev/null); do
            # jps lists itself, already exited; jstack of a dead pid spends ~6 s on macOS before giving up.
            # (Not on Windows: jps prints Windows pids, which MSYS's kill cannot see.)
            [ "$windows" -eq 1 ] || kill -0 "$jp" 2>/dev/null || continue
            echo "== jvm $jp"
            if command -v jstack >/dev/null 2>&1; then bounded "$jvm_seconds" jstack "$jp" 2>&1 | head -n 800 || true
            else bounded "$jvm_seconds" jcmd "$jp" Thread.print 2>&1 | head -n 800 || true; fi
        done
    else
        echo "(jps not installed)"
    fi
    echo "::endgroup::"
}

linux_sections() {
    local pid=$1 task tid
    echo "--- ps"
    if [ "$(uname -s 2>/dev/null)" = Darwin ]; then
        # BSD ps has no --sort; -r sorts by CPU.
        t ps -r -eo pid,ppid,stat,pcpu,etime,args 2>&1 | head -40 || true
        if [ -z "$pid" ]; then echo "(no stard is running)"; return 0; fi
        # No /proc, top -H or gdb on macOS: sample gives every thread's native stack.
        echo "--- sample of $pid"
        if command -v sample >/dev/null 2>&1; then t sample "$pid" 5 2>&1 | head -n 600 || true; else echo "(sample not installed)"; fi
        return 0
    fi
    t ps -eo pid,ppid,stat,pcpu,etime,args --sort=-pcpu 2>/dev/null | head -40 || t ps -eo pid,ppid,stat,pcpu,etime,args | head -40 || true

    if [ -z "$pid" ]; then echo "(no stard is running)"; return 0; fi

    echo "--- threads of $pid (top -H)"
    t top -H -b -n1 -p "$pid" 2>/dev/null | head -60 || echo "(top -H unavailable)"

    echo "--- file descriptors of $pid"
    ls -l "/proc/$pid/fd" 2>/dev/null || echo "(/proc/$pid/fd unavailable)"

    echo "--- kernel stacks of $pid's threads"
    if [ -d "/proc/$pid/task" ]; then
        for task in /proc/"$pid"/task/*; do
            tid=${task##*/}
            echo "thread $tid: comm=$(cat "$task/comm" 2>/dev/null) wchan=$(cat "$task/wchan" 2>/dev/null) syscall=$(cat "$task/syscall" 2>/dev/null)"
            # shellcheck disable=SC2086  # $priv is a command prefix
            t $priv cat "$task/stack" 2>/dev/null | sed 's/^/    /' || true
        done
    else
        echo "(/proc/$pid/task unavailable)"
    fi

    echo "--- gdb backtrace of $pid"
    if command -v gdb >/dev/null 2>&1; then
        # shellcheck disable=SC2086  # $priv is a command prefix
        t $priv gdb -p "$pid" -batch -ex 'thread apply all bt 40' 2>&1 | tail -n 600 || true
    else
        echo "(gdb not installed)"
    fi
}

# Sets pid and scratch for the first stard: both empty when there is none.
find_stard() {
    scratch=""
    if [ "$windows" -eq 1 ]; then
        row=$(windows_stard)
        pid=${row%%$'\t'*}
        [ "$pid" != "$row" ] || pid=""
        [ -z "$pid" ] || scratch=$(windows_scratch "${row#*$'\t'}")
    else
        # shellcheck disable=SC2086  # word splitting of the argument list is the point
        pid=$(pgrep $pgrep_args 2>/dev/null | head -n 1)
        [ -z "$pid" ] || scratch=$(scratch_of "$pid")
    fi
}

if [ "$dump_now" -eq 1 ]; then
    find_stard
    log=""
    [ -z "$scratch" ] || log="$scratch/logs/stard.log"
    if [ -n "$out" ]; then dump "$pid" "$log" 1 2>&1 | tee -a "$out"; else dump "$pid" "$log" 1; fi
    exit 0
fi

watched=""   # pid being watched
size=""      # its log's size at the last poll
since=0      # when that size was first seen
dumped=0     # dumps made for this pid

trap 'exit 0' TERM INT

while :; do
    find_stard
    if [ -z "$pid" ]; then
        watched=""
    else
        log="$scratch/logs/stard.log"
        now=$(date +%s)
        cur=$(wc -c <"$log" 2>/dev/null | tr -d ' ')
        cur=${cur:-none}
        if [ "$pid" != "$watched" ] || [ "$cur" != "$size" ]; then
            watched=$pid
            size=$cur
            since=$now
            dumped=0
        elif [ "$dumped" -lt 2 ] && [ $((now - since)) -ge $((limit + dumped * second)) ]; then
            dumped=$((dumped + 1))
            if [ -n "$out" ]; then dump "$pid" "$log" "$dumped" 2>&1 | tee -a "$out"; else dump "$pid" "$log" "$dumped"; fi
        fi
    fi
    sleep "$poll" &
    wait $! 2>/dev/null
done
