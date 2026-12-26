import Foundation
import StarCore
import StarDaemonMessages
import SwiftProtobuf
import logging

#if os(Windows)
import ucrt
#endif

// MARK: - Protocol FD isolation
//
// The binary frame stream must NOT ride on the process-wide stdout (fd 1), because any code in the
// process — StarCore, OpenCV, a dependency, a stray print()/Log — can write to fd 1 and corrupt the
// stream (this caused a real hang: log text interleaved into frames, the client desynced). JVM
// ProcessBuilder can't hand the child an extra FD portably, and the design rules out sockets for
// Windows, so we isolate the protocol *inside* stard:
//
//   1. dup() the real stdin/stdout (the pipes the parent connected) to PRIVATE fds — the protocol
//      reads/writes only these.
//   2. Redirect fd 1 (stdout) → fd 2 (stderr) and fd 0 (stdin) → /dev/null, so any generic
//      read/write on the process-wide std streams can never touch the protocol.
//
// The client side is unchanged: it still reads the child's stdout pipe, which now carries only
// frames (written via the private dup of the original fd 1).

// Set once in setupProtocolIO() before the reader/writer ever run, then only read — hence
// nonisolated(unsafe) (no concurrent mutation to guard).
nonisolated(unsafe) private var inHandle  = FileHandle.standardInput
nonisolated(unsafe) private var outHandle = FileHandle.standardOutput

// Call ONCE at startup, before any logging or I/O.
func setupProtocolIO() {
#if !os(Windows)
    // A client that has gone away closes its read end of our stdout pipe. The next write then
    // raises SIGPIPE, whose default action ends the process on the spot: no session close, no
    // run-marker clean-up. Ignored, the write fails with EPIPE instead and `writeFrame` reports it.
    signal(SIGPIPE, SIG_IGN)
#endif
#if os(Windows)
    let O_BINARY: Int32 = 0x8000
    let inFD  = _dup(_fileno(stdin))
    let outFD = _dup(_fileno(stdout))
    _ = _setmode(inFD,  O_BINARY)
    _ = _setmode(outFD, O_BINARY)
    _ = _dup2(_fileno(stderr), _fileno(stdout))           // stray stdout writes → stderr
    // stray stdin reads → EOF. freopen rather than _open: _open is variadic, which Swift can't import.
    var reopened: UnsafeMutablePointer<FILE>?
    _ = freopen_s(&reopened, "NUL", "r", stdin)
    inHandle  = FileHandle(fileDescriptor: inFD,  closeOnDealloc: false)
    outHandle = FileHandle(fileDescriptor: outFD, closeOnDealloc: false)
#else
    let inFD  = dup(0)
    let outFD = dup(1)
    _ = dup2(2, 1)                                          // stray stdout writes → stderr
    let devnull = open("/dev/null", O_RDONLY)
    if devnull >= 0 { _ = dup2(devnull, 0); close(devnull) } // stray stdin reads → EOF
    inHandle  = FileHandle(fileDescriptor: inFD,  closeOnDealloc: false)
    outHandle = FileHandle(fileDescriptor: outFD, closeOnDealloc: false)
#endif
}

// MARK: - Autorelease pools

/// Runs `body` in its own autorelease pool. Foundation autoreleases buffers as it reads and writes,
/// and nothing drains them on a thread that never returns, so each request would leak a few KB.
/// Linux and Windows have no autorelease pools.
private func drainingPool<T>(_ body: () -> T) -> T {
#if canImport(ObjectiveC)
    return autoreleasepool(invoking: body)
#else
    return body()
#endif
}

// MARK: - Framing primitives (validated per §6.3)

private func readExactly(_ n: Int, from handle: FileHandle) -> Data? {
    var buf = Data()
    while buf.count < n {
        let chunk = handle.readData(ofLength: n - buf.count)
        if chunk.isEmpty { return nil }
        buf.append(chunk)
    }
    return buf
}

/// The largest frame the daemon will accept. The length prefix is 32 bits; honouring a corrupt or
/// hostile one would try to allocate up to 4 GB for a request that is a few kilobytes at most.
let maxFrameBytes = 256 << 20

func frameLengthIsAcceptable(_ length: Int) -> Bool { length >= 0 && length <= maxFrameBytes }

func readFrame() -> Data? { readFrame(from: inHandle) }

func readFrame(from handle: FileHandle) -> Data? {
    drainingPool {
        guard let lenBytes = readExactly(4, from: handle) else { return nil }
        let len = lenBytes.reduce(0) { ($0 << 8) | Int($1) }
        guard frameLengthIsAcceptable(len) else {
            // Treated like the pipe closing: after a bad length the stream cannot be re-synchronised.
            Log.e("stard: frame length \(len) exceeds the \(maxFrameBytes) byte limit — closing the protocol stream")
            return nil
        }
        return readExactly(len, from: handle)
    }
}

/// Set once a write to the client has failed (it closed the pipe); nothing further is written.
nonisolated(unsafe) private var outputClosed = false

// writeFrame must only be called from the single writer task.
func writeFrame(_ data: Data) {
    guard !outputClosed else { return }
    let n = UInt32(data.count).bigEndian
    var header = Data(count: 4)
    withUnsafeBytes(of: n) { header.replaceSubrange(0..<4, with: $0) }
    do {
        try outHandle.write(contentsOf: header)
        try outHandle.write(contentsOf: data)
    } catch {
        // The client is gone. `FileHandle.write(_:)` would have raised an uncatchable
        // Objective-C exception here (or, with SIGPIPE at its default, killed the process); either
        // way the daemon died without closing its sessions. Stop writing and say so once.
        outputClosed = true
        Log.w("stard: the client closed the output pipe (\(error)); no further frames will be written")
    }
}

// MARK: - StdioTransport

// Owns the single outbound pipe writer and exposes send/sendStream helpers.
actor StdioTransport {
    /// Droppable items (progress snapshots) are not queued once this many envelopes wait to be written.
    static let maxQueuedBeforeDropping = 1024

    private var queued = 0
    private var dropped = 0
    private var droppingLogged = false
    var queuedCount: Int { queued }
    var droppedCount: Int { dropped }

    // Outbound channel: all callers enqueue here; one writer task drains it.
    private let outCh: AsyncStream<Star_V1_Envelope>.Continuation
    private let outStream: AsyncStream<Star_V1_Envelope>

    init() {
        var cont: AsyncStream<Star_V1_Envelope>.Continuation!
        outStream = AsyncStream { cont = $0 }
        outCh = cont
    }

    // Start the single writer. Call once.
    func startWriter() {
        Task.detached(priority: .high) { [outStream] in
            for await envelope in outStream {
                // A busy writer may not leave its thread for a long time, so it drains as it goes.
                drainingPool {
                    do {
                        let data = try envelope.serializedData()
                        writeFrame(data)
                    } catch {
                        Log.e("stard: failed to serialize envelope: \(error)")
                    }
                }
                await self.didWrite()
            }
        }
    }

    /// The oldest envelope still queued, waiting for one if there is none. Only for tests, which never start the writer.
    nonisolated func firstQueuedEnvelope() async -> Star_V1_Envelope? {
        var queue = outStream.makeAsyncIterator()
        return await queue.next()
    }

    // Enqueue one envelope onto the serialized writer.
    func send(_ envelope: Star_V1_Envelope) {
        queued += 1
        outCh.yield(envelope)
    }

    private func didWrite() {
        queued -= 1
        if queued < Self.maxQueuedBeforeDropping / 2, droppingLogged {
            droppingLogged = false
            Log.i("stard: output queue drained; dropped \(dropped) progress snapshots in total")
        }
    }

    // Send a RESPONSE envelope for the given request id.
    func respond(id: UInt64, payload: Data) {
        var env = Star_V1_Envelope()
        env.id = id
        env.kind = .response
        env.payload = payload
        send(env)
    }

    // The error code of an answer that is not a failure: what was asked for has not been made yet.
    // The client shows nothing for it and reports every other error.
    static let notReadyCode: Int32 = 425

    // Send an ERROR envelope for the given request id.
    func sendError(id: UInt64, message: String, code: Int32 = 0) {
        var env = Star_V1_Envelope()
        env.id = id
        env.kind = .error
        env.error = message
        env.errorCode = code
        send(env)
    }

    // Send one STREAM_ITEM for the given request id.
    // A droppable item is a snapshot the next one replaces; it is skipped while the client is not reading.
    func sendStreamItem(id: UInt64, payload: Data, droppable: Bool = false) {
        if droppable && queued >= Self.maxQueuedBeforeDropping {
            dropped += 1
            if !droppingLogged {
                droppingLogged = true
                Log.w("stard: client is not reading; dropping progress snapshots")
            }
            return
        }
        var env = Star_V1_Envelope()
        env.id = id
        env.kind = .streamItem
        env.payload = payload
        send(env)
    }

    // Send STREAM_END for the given request id.
    func sendStreamEnd(id: UInt64) {
        var env = Star_V1_Envelope()
        env.id = id
        env.kind = .streamEnd
        send(env)
    }

    /// Push an unsolicited warning to the client.
    ///
    /// The one message the daemon originates on its own: no id to correlate, no response
    /// expected. A client that ignores NOTIFICATION frames is still correct — which is what
    /// made this safe to add without a protocol version bump, since the v1 client already
    /// dropped unknown envelope kinds.
    func sendWarning(_ warning: StarWarning, restartableConfigPath: String? = nil) {
        var payload = Star_V1_Warning()
        payload.kind = warning.kind.rawValue
        payload.severity = warning.severity.rawValue
        payload.title = warning.title
        payload.message = warning.message
        payload.suggestion = warning.suggestion ?? ""
        payload.restartableConfigPath = restartableConfigPath ?? ""
        payload.passingCondition = warning.describesAPassingCondition

        guard let data = try? payload.serializedData() else { return }

        var env = Star_V1_Envelope()
        env.kind = .notification
        env.method = "Star.Warning"
        env.payload = data
        send(env)
    }

    // Finish the outbound channel (called on graceful shutdown).
    func finish() {
        outCh.finish()
    }
}
