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

    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }

    // Both pipes are drained while the child runs. Waiting for exit first, and only then reading,
    // deadlocks a child that writes more than a pipe holds (64 KB): it blocks on the full pipe,
    // never exits. ffmpeg's `-progress` and probe output get there. Both are read at once because a
    // child that fills one while the parent is blocked reading the other deadlocks just the same.
    // What comes is taken as it comes, rather than read to end of file, so that a pipe which never
    // ends does not hold the call or lose what it has said.
    let collected = ChildOutput(stdoutPipe, stderrPipe)
    defer { collected.stop() }

    do {
        try process.run()
    } catch {
        throw ToolLaunchError(path: executable, underlying: error)
    }

    cancellation?.track(process)
    defer { cancellation?.untrack(process) }

    func status(within seconds: TimeInterval?) -> Int32? {
        awaitExit(of: process, signalled: exited, collecting: collected, within: seconds)
    }

    var timedOut = false
    var ended = status(within: timeout)
    if ended == nil {
        timedOut = true
        process.terminate()
        ended = status(within: killGrace)
        if ended == nil {
            #if os(Windows)
            process.terminate()
            #else
            kill(process.processIdentifier, SIGKILL)
            #endif
            // Bounded too: a child stuck in the kernel (a dead network volume) does not die even of this.
            ended = status(within: 0.5)
        }
    }

    // The rest of the output: at end of file at once, unless a grandchild holds a pipe.
    if ended != nil {
        let drainDeadline = DispatchTime.now() + min(5, timeout ?? 5)
        while !collected.isAtEnd, DispatchTime.now() < drainDeadline {
            collected.collect(for: 0.05)
        }
    }

    // A child that was killed for a cancel did not fail: say so, rather than report its exit code.
    if cancellation?.isCancelled == true { throw CancellationError() }

    let stdout = String(decoding: collected.stdout, as: UTF8.self)
    let stderr = String(decoding: collected.stderr, as: UTF8.self)

    if timedOut, let timeout {
        let failure = ShellOutTimeout(executable: executable, limit: timeout, output: stdout, errorOutput: stderr)
        Log.w("\(executable) \(args.joined(separator: " ")) did not finish within \(timeout) seconds and was stopped")
        throw failure
    }

    if let ended, ended != 0 {
        throw ShellOutError(
            exitCode: ended,
            output: stdout,
            errorOutput: stderr
        )
    }

    return stdout
}


/// The child's status, reading its output meanwhile.  Nil if it has not ended after `seconds` (nil waits for ever).
func awaitExit(of process: Process, signalled: DispatchSemaphore, collecting output: ChildOutput,
               within seconds: TimeInterval?) -> Int32?
{
    let deadline = seconds.map { DispatchTime.now() + $0 } ?? .distantFuture
    while true {
        if let status = exitStatus(of: process, signalled: signalled) { return status }
        if DispatchTime.now() >= deadline { return nil }
        // Output and end of file wake this at once; an exit that closes no pipe is noticed a step later.
        output.collect(for: output.isAtEnd ? 0.005 : 0.05)
    }
}

/// The exit status of `process` (its exit code, or the signal that ended it), nil while it runs.
///
/// `signalled` is what its `terminationHandler` signals, but on Linux that alone is not enough: Foundation learns of the
/// exit there from a descriptor the child inherits, so it says nothing while a grandchild still holds it.  The system is
/// asked too, leaving the child for Foundation to reap (`WNOWAIT`).
private func exitStatus(of process: Process, signalled: DispatchSemaphore) -> Int32? {
    if signalled.wait(timeout: .now()) == .success { return process.terminationStatus }
    #if os(Linux)
    var info = siginfo_t()
    guard waitid(P_PID, id_t(process.processIdentifier), &info, WEXITED | WNOHANG | WNOWAIT) == 0,
          info.si_signo == SIGCHLD
    else { return nil }
    return info._sifields._sigchld.si_status
    #else
    return nil
    #endif
}

#if os(Windows)
/// Collects what a child writes to its pipes: stdout's and stderr's, or one that takes both.
final class ChildOutput {
    private let readers: [PipeReader]

    init(_ pipes: Pipe...) { readers = pipes.map { PipeReader($0) } }

    func collect(for seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }
    func stop() { readers.forEach { $0.stop() } }

    var isAtEnd: Bool { readers.allSatisfy { $0.isAtEnd } }
    var stdout: Data { readers[0].data }
    var stderr: Data { readers.count > 1 ? readers[1].data : Data() }
}

/// Collects what comes out of one pipe.
private final class PipeReader: @unchecked Sendable {
    private let handle: FileHandle
    private let collected = LockedBox(Data())
    private let ended = LockedBox(false)

    init(_ pipe: Pipe) {
        handle = pipe.fileHandleForReading
        handle.readabilityHandler = { [collected, ended] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                ended.set(true)
            } else {
                collected.withValue { $0.append(data) }
            }
        }
    }

    func stop() { handle.readabilityHandler = nil }

    var isAtEnd: Bool { ended.get() }
    var data: Data { collected.get() }
}
#else
/// Collects what a child writes to its pipes (stdout's and stderr's, or one that takes both), on the calling thread.  Not with a `readabilityHandler`: on Linux it
/// can miss an end of file that arrives along with the last of the output.
final class ChildOutput {
    private let handles: [FileHandle]      // kept open while their descriptors are read
    private var descriptors: [Int32]       // -1 once at end of file, which `poll` skips
    private var collected: [Data]
    private var buffer = [UInt8](repeating: 0, count: 65536)

    init(_ pipes: Pipe...) {
        handles = pipes.map { $0.fileHandleForReading }
        descriptors = handles.map { $0.fileDescriptor }
        collected = pipes.map { _ in Data() }
    }

    /// Takes what there is to read, waiting at most `seconds` for some.
    func collect(for seconds: TimeInterval) {
        var polled = descriptors.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
        guard poll(&polled, nfds_t(polled.count), Int32(seconds * 1000)) > 0 else { return }
        for index in polled.indices where polled[index].revents != 0 {
            let count = read(polled[index].fd, &buffer, buffer.count)
            if count > 0 {
                collected[index].append(contentsOf: buffer[0..<count])
            } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                descriptors[index] = -1
            }
        }
    }

    /// Closes the read ends.  Deallocation is not enough: on Linux (Swift 6.4) a `Process` waited for through its
    /// `terminationHandler` keeps its pipes open for ever.
    func stop() {
        for handle in handles { try? handle.close() }
    }

    var isAtEnd: Bool { descriptors.allSatisfy { $0 < 0 } }
    var stdout: Data { collected[0] }
    var stderr: Data { collected.count > 1 ? collected[1] : Data() }
}
#endif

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

