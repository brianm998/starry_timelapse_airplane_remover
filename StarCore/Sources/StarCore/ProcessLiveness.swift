import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WinSDK
#endif

/// Whether a process id still names a running process, for `RunMarkerStore` and `StaleTempFiles`.
enum ProcessLiveness {

    /// - Parameters:
    ///   - pid: ids of 0 and below are not processes, and are never alive.
    ///   - startedBefore: a time at which the process we are asking about was already running.  Windows reuses ids
    ///     quickly, so there a process that started later than this is a different one.  Unused elsewhere.
    static func isAlive(pid: Int32, startedBefore: Date? = nil) -> Bool {
        guard pid > 0 else { return false }
        #if os(Windows)
        guard let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(pid)) else {
            // no such process is "invalid parameter"; anything else (access denied) means there is one
            return GetLastError() != DWORD(ERROR_INVALID_PARAMETER)
        }
        defer { _ = CloseHandle(process) }
        var exitCode: DWORD = 0
        guard GetExitCodeProcess(process, &exitCode) else { return true }
        // 259 is STILL_ACTIVE: a process that has exited can still be opened while a handle to it is held
        if exitCode != 259 { return false }
        if let startedBefore, let started = startTime(of: process) {
            // markers keep whole seconds
            return started <= startedBefore.addingTimeInterval(2)
        }
        return true
        #else
        // Signal 0 sends nothing, it only checks; EPERM means it exists but belongs to someone else.
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
        #endif
    }

    #if os(Windows)
    private static func startTime(of process: HANDLE) -> Date? {
        var created = FILETIME(), exited = FILETIME(), kernel = FILETIME(), user = FILETIME()
        guard GetProcessTimes(process, &created, &exited, &kernel, &user) else { return nil }
        // 100ns ticks since 1601
        let ticks = UInt64(created.dwHighDateTime) << 32 | UInt64(created.dwLowDateTime)
        return Date(timeIntervalSince1970: Double(ticks) / 10_000_000 - 11_644_473_600)
    }
    #endif
}
