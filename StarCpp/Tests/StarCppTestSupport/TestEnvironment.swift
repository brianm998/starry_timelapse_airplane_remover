import Foundation

/// Sets this process's environment variable `name` to `value`, or removes it when `value` is nil.
/// Windows has no `setenv`; `_putenv_s` with an empty value removes the variable.
public func setTestEnvironment(_ name: String, _ value: String?) {
    #if os(Windows)
    _ = _putenv_s(name, value ?? "")
    #else
    if let value { setenv(name, value, 1) } else { unsetenv(name) }
    #endif
}
