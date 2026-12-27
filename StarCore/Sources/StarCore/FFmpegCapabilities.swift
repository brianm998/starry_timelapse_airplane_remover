import Foundation
import logging

/// What the ffmpeg star is running has, and what this machine can actually start.
///
/// The tables in FFmpegCodec.swift list every encoder star knows how to offer, whichever
/// platform's ffmpeg carries it.  Two things narrow that to what a user can use:
///
///  - the ffmpeg in use may not have an encoder at all: VideoToolbox only exists in the Mac
///    build, NVENC only in the Windows and Linux ones, and a build made from source may have
///    dropped a software codec;
///  - a hardware encoder that is built in still needs the hardware.  `h264_nvenc` is in every
///    Windows ffmpeg whether or not the PC has an NVIDIA GPU, and listing it there would be a
///    button that fails.
///
/// The first is answered by `ffmpeg -encoders`.  The second can only be answered by trying, so
/// each hardware encoder is started once, on a few black frames, and the answer is kept for the
/// life of the process.  `warmUp()` does all of it in the background so that the Render Video
/// dialog, which asks, is not the thing that waits.
///
/// If ffmpeg cannot be run at all (a checkout that has not built one, a unit test) nothing is
/// filtered: the tables are then the best information there is, and the export that follows
/// reports the real problem.
public final class FFmpegCapabilities: @unchecked Sendable {

    public static let shared = FFmpegCapabilities()

    /// Runs ffmpeg with the arguments; its exit status and merged output, or nil if it could not
    /// be started.  A parameter so that tests need no ffmpeg.
    typealias Runner = @Sendable (_ arguments: [String]) -> (status: Int32, output: String)?

    private let runner: Runner
    /// How long `isUsable` waits for a hardware answer before saying no.
    private let answerDeadline: TimeInterval

    /// Where the work has got to.  Guarded by `cond`, which is never held while ffmpeg runs.
    private enum State { case idle, listing, probing, done }
    private let cond = NSCondition()
    private var state = State.idle
    /// True once `-encoders` has been answered (or has failed): `listed` is final.
    private var listingFinished = false
    /// Encoder names from `ffmpeg -encoders`; nil if that could not be read.
    private var listed: Set<String>?
    /// The hardware encoders that started.
    private var started: Set<String> = []
    private var loggedDeadline = false

    init(runner: @escaping Runner = FFmpegCapabilities.runBundledFFmpeg,
         answerDeadline: TimeInterval = 30 + 2 + 1) {
        self.runner = runner
        self.answerDeadline = answerDeadline
    }

    /// Reads what ffmpeg has and tries its hardware encoders, off the calling thread.
    public func warmUp() {
        cond.lock()
        guard state == .idle else { cond.unlock(); return }
        state = .listing
        cond.unlock()
        DispatchQueue.global(qos: .utility).async { [self] in
            load()
        }
    }

    /// True if `encoder` can be used: this ffmpeg has it, and for a hardware encoder it starts
    /// on this machine.  A software encoder is answered as soon as the listing is read; a hardware
    /// one waits for the probes, but only until `answerDeadline`, after which it is not offered
    /// (a button that may hang is worse than a missing one).
    public func isUsable(_ encoder: FFmpegEncoder) -> Bool {
        warmUp()
        let deadline = Date().addingTimeInterval(answerDeadline)

        cond.lock()
        defer { cond.unlock() }
        while !listingFinished {
            if !cond.wait(until: deadline) { break }
        }
        // Listing failed, or did not answer in time: nothing is narrowed.
        guard listingFinished, let listed else { return true }
        guard listed.contains(encoder.rawValue) else { return false }
        guard encoder.isHardware else { return true }
        while state != .done {
            if !cond.wait(until: deadline) {
                if !loggedDeadline {
                    loggedDeadline = true
                    Log.w("the hardware encoder probes have not finished; not offering hardware encoders until they do")
                }
                return false
            }
        }
        return started.contains(encoder.rawValue)
    }

    // MARK: -

    /// Phase 1 lists the encoders (quick) and publishes them; phase 2 starts the hardware ones
    /// and publishes which did.  Called once, by `warmUp`; the lock is not held while ffmpeg runs.
    private func load() {
        var names: Set<String>?
        if let result = runner(["-hide_banner", "-encoders"]), result.status == 0 {
            names = Self.encoderNames(inListing: result.output)
        } else {
            Log.w("could not list ffmpeg's encoders (\(ToolPaths.ffmpeg)); not narrowing the encoder list")
        }

        // Only the ones the dialog could offer: a hardware encoder with no software pixel format
        // (the Vulkan and VAAPI ones) is not reachable from still images, so is not worth starting.
        let candidates = names.map { names in
            FFmpegEncoder.allCases.filter {
                $0.isHardware && names.contains($0.rawValue) && !$0.usablePixelFormats.isEmpty
            }
        } ?? []

        cond.lock()
        listed = names
        listingFinished = true
        state = candidates.isEmpty ? .done : .probing
        cond.broadcast()
        cond.unlock()
        guard !candidates.isEmpty else { return }

        let outcomes = ProbeOutcomes()
        let runner = self.runner
        DispatchQueue.concurrentPerform(iterations: candidates.count) { index in
            let encoder = candidates[index]
            outcomes.record(encoder.rawValue, works: Self.starts(encoder, using: runner))
        }

        cond.lock()
        started = outcomes.names
        state = .done
        cond.broadcast()
        cond.unlock()
        Log.i("hardware encoders that start here: \(outcomes.names.sorted().joined(separator: ", "))")
    }

    /// Encodes three black frames with `encoder` and throws the result away.
    static func starts(_ encoder: FFmpegEncoder, using runner: Runner) -> Bool {
        guard let pixelFormat = encoder.usablePixelFormats.first else { return false }
        let arguments = [
            "-hide_banner", "-nostdin", "-loglevel", "error",
            "-f", "lavfi", "-i", "color=c=black:s=1280x720:r=24",
            "-frames:v", "3",
            "-c:v", encoder.rawValue, "-pix_fmt", pixelFormat.rawValue,
            "-f", "null", "-",
        ]
        guard let result = runner(arguments) else { return false }
        return result.status == 0
    }

    /// The names in `ffmpeg -encoders`: after the `------` line, each row is six flag
    /// characters, then the name.
    static func encoderNames(inListing listing: String) -> Set<String> {
        var names: Set<String> = []
        var inTable = false
        for line in listing.split(whereSeparator: \.isNewline) {
            if !inTable {
                inTable = line.trimmingCharacters(in: .whitespaces).hasPrefix("------")
                continue
            }
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            if fields.count >= 2, fields[0].count == 6 {
                names.insert(String(fields[1]))
            }
        }
        return names
    }

    /// Runs the bundled ffmpeg; see `run(executable:arguments:timeout:killGrace:)`.
    static func runBundledFFmpeg(_ arguments: [String]) -> (status: Int32, output: String)? {
        run(executable: ToolPaths.ffmpeg, arguments: arguments)
    }

    /// Runs `executable`, giving up on it after `timeout` seconds: a hardware encoder whose driver
    /// hangs must not hang the app.  It is asked to stop (SIGTERM) at `timeout` and killed
    /// (SIGKILL) `killGrace` later if it ignored that.  Nothing here waits for ever: the exit is
    /// awaited with a bound, and the output is read as it comes, so a grandchild that keeps the
    /// pipe open cannot hold the call.  Nil if it could not be started, or did not end at all.
    /// A process that had to be stopped never reports success.
    static func run(executable: String,
                    arguments: [String],
                    timeout: TimeInterval = 30,
                    killGrace: TimeInterval = 2) -> (status: Int32, output: String)?
    {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        let buffer = LockedBox(Data())
        let eof = DispatchSemaphore(value: 0)
        // Closed on the way out, not left to deallocation (see `ChildOutput.stop`); held while it is read, so a handler
        // still in flight never reads a closed handle.  End of file is no guide: on Linux the handler can miss it.
        let pipeClosed = LockedBox(false)
        defer {
            pipe.fileHandleForReading.readabilityHandler = nil
            pipeClosed.withValue { closed in
                try? pipe.fileHandleForReading.close()
                closed = true
            }
        }
        pipe.fileHandleForReading.readabilityHandler = { handle in
            guard let data = pipeClosed.withValue({ closed in closed ? nil : handle.availableData }) else { return }
            if data.isEmpty {
                handle.readabilityHandler = nil
                eof.signal()
            } else {
                buffer.withValue { $0.append(data) }
            }
        }
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return nil
        }

        let timedOut = LockedBox(false)
        let terminate = DispatchWorkItem {
            guard process.isRunning else { return }
            timedOut.set(true)
            process.terminate()
        }
        let killItem = DispatchWorkItem {
            guard process.isRunning else { return }
            #if os(Windows)
            process.terminate()
            #else
            kill(process.processIdentifier, SIGKILL)
            #endif
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: terminate)
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout + killGrace, execute: killItem)

        let waited = exited.wait(timeout: .now() + timeout + killGrace + 0.5)
        terminate.cancel()
        killItem.cancel()
        if waited == .timedOut {
            pipe.fileHandleForReading.readabilityHandler = nil
            return nil
        }
        // The rest of the output: at end of file at once, unless a grandchild holds the pipe.
        _ = eof.wait(timeout: .now() + 1)
        pipe.fileHandleForReading.readabilityHandler = nil

        var status = process.terminationStatus
        if timedOut.get(), status == 0 { status = 124 }
        return (status, String(decoding: buffer.get(), as: UTF8.self))
    }
}

/// The probes run concurrently and each reports once.
private final class ProbeOutcomes: @unchecked Sendable {
    private let lock = NSLock()
    private var started: Set<String> = []

    func record(_ name: String, works: Bool) {
        guard works else { return }
        lock.lock()
        started.insert(name)
        lock.unlock()
    }

    var names: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return started
    }
}
