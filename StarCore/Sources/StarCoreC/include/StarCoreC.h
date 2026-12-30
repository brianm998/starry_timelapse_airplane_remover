#pragma once
#include <stdint.h>

/// Returns the memory the machine can still hand out, in bytes, system-wide: free, purgeable
/// and file-backed pages on macOS, MemAvailable on Linux, and on Windows the smaller of the
/// free physical memory and the available commit.
/// Returns 0 on failure (caller should fall back to a default estimate).
uint64_t star_available_system_memory(void);

/// The pieces `star_available_system_memory` is made of, plus what it leaves out, in bytes.
/// For diagnosing "why does star think the machine is short of memory": a figure that is
/// low because the compressor holds a lot reads very differently from one that is low
/// because file cache is not being counted.
typedef struct {
    uint64_t total;       ///< physical memory
    uint64_t free_bytes;  ///< free (includes speculative)
    uint64_t inactive;    ///< inactive queue — NOT counted as available
    uint64_t active;
    uint64_t wired;
    uint64_t purgeable;   ///< counted as available
    uint64_t file_backed; ///< external pages (file cache), counted as available
    uint64_t anonymous;   ///< internal pages, not counted
    uint64_t compressed;  ///< held by the compressor, not counted
    uint64_t available;   ///< what `star_available_system_memory` returns
} StarMemoryBreakdown;

/// Fills `out`. Returns 0 on success, -1 where the platform has no such breakdown (off macOS).
int star_system_memory_breakdown(StarMemoryBreakdown *out);

/// Returns this process's current memory footprint in bytes, or 0 on failure.
///
/// On macOS this is `phys_footprint` from TASK_VM_INFO — the same number Activity
/// Monitor shows as "Memory" and what the jetsam limit is measured against, so it is
/// the right thing to compare a reservation estimate against. Elsewhere it is the
/// resident set size.
///
/// Used to measure what an operation actually peaks at, so the per-op memory
/// multipliers can be derived from measurement instead of guessed.
uint64_t star_process_footprint(void);

/// Returns the number of *physical* cores on this machine, or 0 if that cannot be
/// determined.
///
/// Distinct from `ProcessInfo.processorCount`, which is the logical count — on a
/// hyperthreaded machine, twice the cores.  star's heavy operations (SIFT, warps, blob
/// analysis) are compute- and memory-bandwidth-bound, and two of them on the two threads of
/// one core contend for the same execution units rather than running twice as fast, while
/// each still reserves a full frame's worth of RAM.  0 means "unknown", and the caller
/// falls back to the logical count.
uint32_t star_physical_core_count(void);

// --- Fatal signal handling ---------------------------------------------------
//
// See crash_handler.c for why this is C and not Swift. In short: a signal handler may
// call only async-signal-safe functions, and any Swift function may allocate.

/// Install handlers for the fatal signals star can catch: SIGSEGV, SIGILL, SIGFPE,
/// SIGABRT, and (off Windows) SIGBUS and SIGTRAP.
///
/// The handler writes a human-readable block to stderr, appends one line to `log_path`
/// naming the signal, creates `note_path` containing the signal's name, and then hands the
/// signal back to the OS so its own crash report — the one with the backtrace — is still
/// written.
///
/// On Windows everything but SIGABRT is caught as an unhandled exception, on any thread.
///
/// Both paths are copied into static buffers, so the caller's strings need not outlive the
/// call. Either may be NULL or empty, in which case that write is skipped. Idempotent;
/// returns 0.
int star_install_crash_handlers(const char *note_path, const char *log_path);

/// Change the file the handler appends its "star received SIGxxx" line to.
///
/// Separate from install because the clients learn where their log file went *after* the
/// point at which handlers should already be armed.
void star_set_crash_log_path(const char *log_path);

/// Change the file the handler creates to record the signal for the next launch.
void star_set_crash_note_path(const char *note_path);

/// Whether `star_install_crash_handlers` has run. For tests and diagnostics.
int star_crash_handlers_installed(void);
