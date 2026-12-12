#if !os(Windows)
import Foundation

/// Runs `body` with the process's file-size limit at `bytes`, so any write that would extend a
/// file past it fails with `EFBIG` while `unlink` and small writes still work: a full disk,
/// in-process.  Per-process, so keep the body short.
#if os(Linux)
private let fsizeResource = __rlimit_resource_t(RLIMIT_FSIZE.rawValue)
#else
private let fsizeResource = RLIMIT_FSIZE
#endif

func withFileSizeLimit<T>(_ bytes: rlim_t, _ body: () throws -> T) rethrows -> T {
    var old = rlimit()
    getrlimit(fsizeResource, &old)
    let oldHandler = signal(SIGXFSZ, SIG_IGN)
    var limited = old
    limited.rlim_cur = bytes
    setrlimit(fsizeResource, &limited)
    defer {
        setrlimit(fsizeResource, &old)
        signal(SIGXFSZ, oldHandler)
    }
    return try body()
}
#endif
