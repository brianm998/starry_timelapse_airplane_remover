import Foundation

// shell out stuff

/// Ends the children `shellOut` runs under it, for a caller that gave up on what they were reading: `cancel()` kills the one that
/// is running and no later one is started.  It is the current one (`$current.withValue`) rather than a parameter, so the probes in
/// between keep their signatures.  `killAllLive()` cancels every one that has a child running, for a process that is quitting.
final class ChildCancellation: @unchecked Sendable {
    @TaskLocal static var current: ChildCancellation?

    private let lock = NSLock()
    private var cancelled = false
    private var children: [Process] = []

    private struct Registry {
        var killed = false
        var holders: [ObjectIdentifier: ChildCancellation] = [:]
    }
    private static let live = LockedBox(Registry())

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let running = children
        lock.unlock()
        for process in running { Self.kill(process) }
    }

    /// Call before starting a child.
    func throwIfCancelled() throws {
        if Self.live.get().killed { cancel() }
        if isCancelled { throw CancellationError() }
    }

    /// Call once the child is running; it is killed at once if a cancel arrived while it was being started.
    func track(_ process: Process) {
        lock.lock()
        children.append(process)
        let alreadyCancelled = cancelled
        lock.unlock()
        let quitting = Self.live.withValue { registry -> Bool in
            registry.holders[ObjectIdentifier(self)] = self
            return registry.killed
        }
        if alreadyCancelled || quitting { cancel() }
    }

    func untrack(_ process: Process) {
        lock.lock()
        children.removeAll { $0 === process }
        let idle = children.isEmpty
        lock.unlock()
        if idle { Self.live.withValue { _ = $0.holders.removeValue(forKey: ObjectIdentifier(self)) } }
    }

    /// Kill every such child, and start no more.  Callable from any thread; never waits.
    static func killAllLive() {
        let holders = live.withValue { registry -> [ChildCancellation] in
            registry.killed = true
            return Array(registry.holders.values)
        }
        for holder in holders { holder.cancel() }
    }

    /// Test seam: undo `killAllLive()`'s mark.
    static func resetAfterTerminateForTesting() {
        live.withValue { $0.killed = false }
    }

    private static func kill(_ process: Process) {
        guard process.isRunning else { return }
        #if os(Windows)
        process.terminate()
        #else
        _ = Foundation.kill(process.processIdentifier, SIGKILL)
        #endif
    }
}


func shellOut(
  to executable: String,        // needs full path name
  arguments args: [String],
  at workingDirectory: String? = nil) throws -> String
{
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = args
    
    // Set working directory if provided
    if let workingDirectory = workingDirectory {
        process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)
    }

    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe
    // Never the parent's stdin.  A child that inherits it can read it, and ffmpeg does, for
    // keypresses: whatever else is reading the same terminal or pipe loses those bytes, and a
    // stray `q` ends the encode.  (stard already points its own stdin at /dev/null; the gui and
    // the cli do not.)
    process.standardInput = FileHandle.nullDevice

    let cancellation = ChildCancellation.current
    try cancellation?.throwIfCancelled()

    do {
        try process.run()
    } catch {
        throw ToolLaunchError(path: executable, underlying: error)
    }

    cancellation?.track(process)
    defer { cancellation?.untrack(process) }

    // Both pipes are drained while the child runs. Waiting for exit first, and only then reading,
    // deadlocks a child that writes more than a pipe holds (64 KB): it blocks on the full pipe,
    // never exits, and `waitUntilExit` never returns. ffmpeg's `-progress` and probe output get
    // there. Each pipe has a reader of its own because a child that fills one while the parent is
    // blocked reading the other deadlocks just the same.
    let collected = PipeCollector()
    let readers = DispatchGroup()
    for (pipe, isStdout) in [(stdoutPipe, true), (stderrPipe, false)] {
        readers.enter()
        DispatchQueue.global().async {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            collected.set(data, stdout: isStdout)
            readers.leave()
        }
    }
    process.waitUntilExit()
    readers.wait()

    // A child that was killed for a cancel did not fail: say so, rather than report its exit code.
    if cancellation?.isCancelled == true { throw CancellationError() }

    let stdoutData = collected.stdout
    let stderrData = collected.stderr
    let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
    let stderr = String(data: stderrData, encoding: .utf8) ?? ""

    if process.terminationStatus != 0 {
        throw ShellOutError(
            exitCode: process.terminationStatus,
            output: stdout,
            errorOutput: stderr
        )
    }

    return stdout
}


/// What the two reader threads collected.
private final class PipeCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var out = Data(), err = Data()
    func set(_ data: Data, stdout: Bool) {
        lock.lock(); defer { lock.unlock() }
        if stdout { out = data } else { err = data }
    }
    var stdout: Data { lock.lock(); defer { lock.unlock() }; return out }
    var stderr: Data { lock.lock(); defer { lock.unlock() }; return err }
}

struct ShellOutError: Error, CustomStringConvertible {
    let exitCode: Int32
    let output: String
    let errorOutput: String
    
    var description: String {
        return """
        ShellOutError: Exit code \(exitCode)
        STDOUT:
        \(output)
        
        STDERR:
        \(errorOutput)
        """
    }
}

