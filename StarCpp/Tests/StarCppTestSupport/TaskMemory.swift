#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
import Foundation
#endif

/// This process's resident memory in bytes, or 0 where it cannot be read.
///
/// On macOS this is `phys_footprint` from `task_info(TASK_VM_INFO)`. The task port comes from
/// `task_self_trap()`: the SDK's `mach_task_self()` is a function-like macro Swift cannot import, and
/// reading the SDK's task-port global is a Swift 6 concurrency error on older SDKs. On Linux it is
/// the resident set from `/proc/self/statm`. Windows has no implementation and reports 0.
public func currentTaskPhysFootprint() -> UInt64 {
    #if canImport(Darwin)
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(task_self_trap(), task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return kr == KERN_SUCCESS ? info.phys_footprint : 0
    #elseif canImport(Glibc)
    guard let statm = try? String(contentsOfFile: "/proc/self/statm", encoding: .utf8) else { return 0 }
    let fields = statm.split(separator: " ")
    guard fields.count > 1, let pages = UInt64(fields[1]) else { return 0 }
    return pages * UInt64(sysconf(Int32(_SC_PAGESIZE)))
    #else
    return 0
    #endif
}
