import Darwin

/// This process's `phys_footprint` from `task_info(TASK_VM_INFO)`, or 0 when the call fails.
///
/// The task port comes from `task_self_trap()`: the SDK's `mach_task_self()` is a function-like
/// macro Swift cannot import, and reading the SDK's task-port global is a Swift 6 concurrency
/// error on older SDKs.
func currentTaskPhysFootprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(task_self_trap(), task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return kr == KERN_SUCCESS ? info.phys_footprint : 0
}
