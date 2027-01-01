import Foundation
import logging

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/// Reads original frames into the OS page cache ahead of the ops that will need them, for an input
/// volume so slow that the first read of a frame dominates the op that does it.
///
/// An opt-in prototype: nothing happens unless `STAR_READ_AHEAD_MB` is a positive whole number,
/// which caps the bytes read but not yet asked for.  Free memory bounds it further
/// (`MemoryMonitor.readAheadAllowance`).  The bytes are read and thrown away; nothing is decoded
/// and nothing is kept, so a page the OS drops before use costs one wasted read and nothing else.
/// See plans/APPLE_SILICON_IO.md.
public final class OriginalReadAhead: @unchecked Sendable {

    public static let environmentKey = "STAR_READ_AHEAD_MB"

    /// Reads `path`, asking `abandon` between pieces whether to give up, and returns the bytes read.
    typealias Read = @Sendable (_ path: String, _ abandon: @escaping @Sendable () -> Bool) async throws -> Int

    private let capBytes: UInt64
    private let allowance: @Sendable () async -> UInt64
    private let read: Read
    private let fileSize: @Sendable (String) -> Int?
    private let pollInterval: Duration

    private let lock = NSLock()
    private var stopped = false
    private var task: Task<Void, Never>?
    private var demandedPaths: Set<String> = []
    /// Files read and not yet demanded, with their sizes: what the window holds.
    private var unclaimed: [String: UInt64] = [:]
    private var unclaimedBytes: UInt64 = 0

    struct Stats: Equatable {
        var filesRead = 0
        var bytesRead: UInt64 = 0
        var readSeconds = 0.0
        /// Demanded before the reader got to them, so never read here.
        var demandedFirst = 0
        var readThenDemanded = 0
        var waitSeconds = 0.0
    }
    private var counts = Stats()

    var stats: Stats { lock.withLock { counts } }
    var outstandingBytes: UInt64 { lock.withLock { unclaimedBytes } }

    /// nil `allowance` and `read` are the live ones.  They are not default arguments: Linux's
    /// compiler warns there that their `await` has nothing to wait for.
    init(capBytes: UInt64,
         allowance: (@Sendable () async -> UInt64)? = nil,
         read: Read? = nil,
         fileSize: @escaping @Sendable (String) -> Int? = { path in
             ((try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? NSNumber)?.intValue
         },
         pollInterval: Duration = .milliseconds(200))
    {
        self.capBytes = capBytes
        self.allowance = allowance ?? { await Self.liveAllowance() }
        self.read = read ?? { try await Self.readIntoPageCache($0, abandon: $1) }
        self.fileSize = fileSize
        self.pollInterval = pollInterval
    }

    private static func liveAllowance() async -> UInt64 {
        await MemoryMonitor.shared.readAheadAllowance()
    }

    /// nil, so that nothing changes, unless `STAR_READ_AHEAD_MB` is a positive whole number.
    static func fromEnvironment(_ environment: [String: String] = ProcessInfo.processInfo.environment)
      -> OriginalReadAhead?
    {
        guard let text = environment[environmentKey],
              let megabytes = UInt64(text), megabytes > 0, megabytes <= UInt64.max / (1024 * 1024)
        else { return nil }
        return OriginalReadAhead(capBytes: megabytes * 1024 * 1024)
    }

    // MARK: - running

    private static let registryLock = NSLock()
    nonisolated(unsafe) private static var running: [ObjectIdentifier: OriginalReadAhead] = [:]

    /// Tells every running reader that `path` is being read for real, which frees its place in
    /// the window and stops it being read ahead.
    static func demanded(_ path: String) {
        let readers = registryLock.withLock { Array(running.values) }
        for reader in readers { reader.demanded(path) }
    }

    static func stopAll() {
        let readers = registryLock.withLock { Array(running.values) }
        for reader in readers { reader.stop() }
    }

    func demanded(_ path: String) {
        lock.withLock {
            demandedPaths.insert(path)
            if let size = unclaimed.removeValue(forKey: path) {
                unclaimedBytes -= size
                counts.readThenDemanded += 1
            }
        }
    }

    /// Read `paths` in order.  Does nothing if already started or stopped.
    func start(paths: [String]) {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped, task == nil else { return }
        // registered before the task runs, so no demand is missed
        Self.registryLock.withLock { Self.running[ObjectIdentifier(self)] = self }
        task = Task.detached(priority: .utility) { [self] in
            await run(paths)
            // Demands are counted until `stop()`, so the summary waits for it.
            while !isStopped { try? await Task.sleep(for: pollInterval) }
            logSummary()
        }
    }

    /// End reading.  Safe to call any number of times.
    func stop() {
        let running = lock.withLock {
            stopped = true
            return task
        }
        running?.cancel()
        Self.registryLock.withLock { Self.running[ObjectIdentifier(self)] = nil }
    }

    /// `stop()`, and wait for the task, so its summary is logged before the run reports done.
    func finish() async {
        stop()
        await waitUntilFinished()
    }

    /// Returns once the reading task has ended.
    func waitUntilFinished() async {
        await lock.withLock { task }?.value
    }

    private var isStopped: Bool { lock.withLock { stopped } }

    private func isDemanded(_ path: String) -> Bool {
        lock.withLock { demandedPaths.contains(path) }
    }

    private func run(_ paths: [String]) async {
        for path in paths {
            if isStopped { return }
            if skipIfDemanded(path) { continue }
            guard let size = fileSize(path).map({ UInt64(max(0, $0)) }), size <= capBytes else { continue }
            guard await waitForRoom(for: size, path: path) else {
                if isStopped { return }
                continue
            }
            let started = Date()
            do {
                let bytes = try await read(path) { [self] in isStopped || isDemanded(path) }
                lock.withLock {
                    counts.readSeconds += Date().timeIntervalSince(started)
                    guard bytes > 0 else { return }
                    counts.filesRead += 1
                    counts.bytesRead += UInt64(bytes)
                    // demanded while it was being read: it is not waiting for anyone
                    if demandedPaths.contains(path) {
                        counts.readThenDemanded += 1
                    } else {
                        unclaimedBytes += size - (unclaimed.updateValue(size, forKey: path) ?? 0)
                    }
                }
            } catch {
                if isStopped { return }
                Log.d("read-ahead of \(path) failed: \(error)")
            }
        }
    }

    private func skipIfDemanded(_ path: String) -> Bool {
        lock.withLock {
            let demanded = demandedPaths.contains(path)
            if demanded { counts.demandedFirst += 1 }
            return demanded
        }
    }

    /// Waits until `size` more bytes fit the window.  false if stopped, or `path` was demanded meanwhile.
    private func waitForRoom(for size: UInt64, path: String) async -> Bool {
        let started = Date()
        defer {
            let waited = Date().timeIntervalSince(started)
            lock.withLock { counts.waitSeconds += waited }
        }
        while !isStopped {
            if skipIfDemanded(path) { return false }
            let limit = min(capBytes, await allowance())
            if isStopped { return false }
            let held = outstandingBytes
            if held <= limit, size <= limit - held { return true }
            try? await Task.sleep(for: pollInterval)
        }
        return false
    }

    private func logSummary() {
        let s = stats
        let megabytes = s.bytesRead / (1024 * 1024)
        let readSeconds = String(format: "%.1f", s.readSeconds)
        let waitSeconds = String(format: "%.1f", s.waitSeconds)
        Log.i("""
              read-ahead: \(s.filesRead) files, \(megabytes)MB read in \(readSeconds)s; \
              \(s.demandedFirst) demanded before reached, \(s.readThenDemanded) read then demanded; \
              \(waitSeconds)s waiting on the bound
              """)
    }

    /// The live read.  Takes one of the volume's streams, in its turn behind the reads that are
    /// waiting; counted as no bytes, since the read that follows counts them.  Cached (no
    /// `F_NOCACHE`), which is the point.
    static func readIntoPageCache(_ path: String,
                                  abandon: @escaping @Sendable () -> Bool) async throws -> Int
    {
        try await IOWork.runUnlessCancelled(path: path, bytes: 0) {
            if abandon() { return 0 }
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            var total = 0
            while !abandon() {
                let count: Int = try autoreleasepoolIfAvailable {
                    try handle.read(upToCount: 8 * 1024 * 1024)?.count ?? 0
                }
                if count == 0 { break }
                total += count
            }
            return total
        }
    }

    private static func autoreleasepoolIfAvailable<T>(_ work: () throws -> T) throws -> T {
        #if canImport(Darwin)
        return try autoreleasepool { try work() }
        #else
        return try work()
        #endif
    }
}
