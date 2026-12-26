import Foundation
import logging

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
        for process in running { Self.end(process) }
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

    private static func end(_ process: Process) {
        guard process.isRunning else { return }
        #if os(Windows)
        process.terminate()
        #else
        kill(process.processIdentifier, SIGKILL)
        #endif
    }
}


/// How long `shellOut` lets a child run.
enum ShellOutLimit {
    /// For a probe, which reads a header or a list and answers at once.  The same as `FFmpegCapabilities.run`.
    static let probe: TimeInterval = 30

    /// For a probe that reads (or decodes) every frame of a video, which takes longer the bigger the video is: the time
    /// reading it at 1 MB/s would take, and at least ten minutes.
    static func wholeFile(_ path: String) -> TimeInterval {
        let bytes = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.doubleValue ?? 0
        return max(600, bytes / 1_000_000)
    }
}

/// Runs `executable` and returns what it wrote to stdout.  Output that is not valid UTF-8 (ffmpeg echoes file names and
/// metadata as they are stored) has the bad bytes replaced; the rest is kept.
///
/// A child still running after `timeout` seconds is asked to stop (SIGTERM), killed `killGrace` later if it ignored that,
/// and reported as `ShellOutTimeout`.  Pass nil for work that has no limit, like an encode.  A grandchild that keeps
/// the output pipes open holds the call for a few seconds at most.
func shellOut(
  to executable: String,        // needs full path name
  arguments args: [String],
  at workingDirectory: String? = nil,
  timeout: TimeInterval? = ShellOutLimit.probe,
  killGrace: TimeInterval = 2) throws -> String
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

    // Both pipes are drained while the child runs. Waiting for exit first, and only then reading,
    // deadlocks a child that writes more than a pipe holds (64 KB): it blocks on the full pipe,
    // never exits. ffmpeg's `-progress` and probe output get there. Each pipe has a reader of its
    // own because a child that fills one while the parent is blocked reading the other deadlocks
    // just the same. The readers take what comes as it comes, rather than read to end of file, so
    // that a pipe which never ends does not hold a thread or lose what it has said.
    let stdoutReader = PipeReader(stdoutPipe)
    let stderrReader = PipeReader(stderrPipe)
    defer {
        stdoutReader.stop()
        stderrReader.stop()
    }
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }

    do {
        try process.run()
    } catch {
        throw ToolLaunchError(path: executable, underlying: error)
    }

    cancellation?.track(process)
    defer { cancellation?.untrack(process) }

    var timedOut = false
    var ended = true
    if let timeout {
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if exited.wait(timeout: .now() + killGrace) == .timedOut {
                #if os(Windows)
                process.terminate()
                #else
                kill(process.processIdentifier, SIGKILL)
                #endif
                // Bounded too: a child stuck in the kernel (a dead network volume) does not die even of this.
                ended = exited.wait(timeout: .now() + 0.5) == .success
            }
        }
    } else {
        exited.wait()
    }

    // The rest of the output: at end of file at once, unless a grandchild holds a pipe.
    let drainDeadline = DispatchTime.now() + min(5, timeout ?? 5)
    if ended {
        stdoutReader.waitForEnd(until: drainDeadline)
        stderrReader.waitForEnd(until: drainDeadline)
    }

    // A child that was killed for a cancel did not fail: say so, rather than report its exit code.
    if cancellation?.isCancelled == true { throw CancellationError() }

    let stdout = String(decoding: stdoutReader.data, as: UTF8.self)
    let stderr = String(decoding: stderrReader.data, as: UTF8.self)

    if timedOut, let timeout {
        let failure = ShellOutTimeout(executable: executable, limit: timeout, output: stdout, errorOutput: stderr)
        Log.w("\(executable) \(args.joined(separator: " ")) did not finish within \(timeout) seconds and was stopped")
        throw failure
    }

    if process.terminationStatus != 0 {
        throw ShellOutError(
            exitCode: process.terminationStatus,
            output: stdout,
            errorOutput: stderr
        )
    }

    return stdout
}


/// Collects what comes out of one pipe.
private final class PipeReader: @unchecked Sendable {
    private let handle: FileHandle
    private let collected = LockedBox(Data())
    private let end = DispatchSemaphore(value: 0)

    init(_ pipe: Pipe) {
        handle = pipe.fileHandleForReading
        handle.readabilityHandler = { [collected, end] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                end.signal()
            } else {
                collected.withValue { $0.append(data) }
            }
        }
    }

    func waitForEnd(until deadline: DispatchTime) {
        _ = end.wait(timeout: deadline)
    }

    func stop() {
        handle.readabilityHandler = nil
    }

    var data: Data { collected.get() }
}

/// A child that was stopped for running past its time limit.
struct ShellOutTimeout: Error, CustomStringConvertible {
    let executable: String
    let limit: TimeInterval
    let output: String
    let errorOutput: String

    var description: String {
        return """
        ShellOutTimeout: \(executable) did not finish within \(limit) seconds
        STDOUT:
        \(output)

        STDERR:
        \(errorOutput)
        """
    }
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

