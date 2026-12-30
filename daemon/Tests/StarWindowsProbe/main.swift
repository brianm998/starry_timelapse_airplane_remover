// Test helper, not shipped: WindowsCrashReportTests runs it to see what a real process leaves behind.
//
//   StarWindowsProbe crash <directory>       installs the crash handlers, then reads an unmapped address on a second thread
//   StarWindowsProbe interrupt <directory>   begins a run, then sends itself Ctrl-C
//
// The run marker directory of `interrupt` is STAR_RUN_MARKER_DIR, set by the test.
#if os(Windows)
import Foundation
import StarCore
import WinSDK

let arguments = CommandLine.arguments
guard arguments.count == 3 else { exit(2) }
let directory = URL(fileURLWithPath: arguments[2], isDirectory: true)

// no error dialog to wait on
_ = SetErrorMode(UINT(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX))

switch arguments[1] {
case "crash":
    StarCrashHandler.install(directory: directory)
    // never nil, which Swift traps on itself
    Thread { [address = 8 * arguments.count] in
        UnsafeMutablePointer<Int>(bitPattern: address)!.pointee = 1
    }.start()
    Sleep(30_000)
    exit(3)

case "interrupt":
    // A console of our own, so that the Ctrl-C reaches nobody else.
    _ = FreeConsole()
    guard AllocConsole() else { exit(4) }
    // Ctrl-C may have been inherited as ignored.
    _ = SetConsoleCtrlHandler(nil, false)
    StarShutdown.install(clientName: "probe", quiet: true)
    await RunMarkerStore.shared.begin(client: "probe")
    let markers = (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?
      .filter { $0.hasSuffix(".json") }.count ?? 0
    try? Data("\(markers)".utf8).write(to: directory.appendingPathComponent("markers-before"))
    guard GenerateConsoleCtrlEvent(DWORD(CTRL_C_EVENT), 0) else { exit(5) }
    try? await Task.sleep(nanoseconds: 30_000_000_000)
    exit(3)

default:
    exit(2)
}
#endif
