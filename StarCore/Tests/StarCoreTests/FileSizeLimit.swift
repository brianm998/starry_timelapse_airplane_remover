#if !os(Windows)
import Foundation

/// Runs `body` with the process's file-size limit at `bytes`, so any write that would extend a
/// file past it fails with `EFBIG` while `unlink` and small writes still work: a full disk,
/// in-process.  Per-process, so keep the body short.
func withFileSizeLimit<T>(_ bytes: rlim_t, _ body: () throws -> T) rethrows -> T {
    var old = rlimit()
    getrlimit(RLIMIT_FSIZE, &old)
    let oldHandler = signal(SIGXFSZ, SIG_IGN)
    var limited = old
    limited.rlim_cur = bytes
    setrlimit(RLIMIT_FSIZE, &limited)
    defer {
        setrlimit(RLIMIT_FSIZE, &old)
        signal(SIGXFSZ, oldHandler)
    }
    return try body()
}
#endif
