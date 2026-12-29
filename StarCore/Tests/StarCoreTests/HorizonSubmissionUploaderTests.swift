import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking   // URLSession lives here on Linux
#endif
import StarCppBridge
@testable import StarCore

#if canImport(Darwin) || canImport(Glibc)

/// The uploader against a stub relay (`HorizonStubRelay`), with real packaged submissions.
final class HorizonSubmissionUploaderTests: XCTestCase {

    private var root: URL!
    private var relay: HorizonStubRelay!
    private let sleeps = Sleeps()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
          .appendingPathComponent("HorizonUploader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        relay = try HorizonStubRelay(partSize: 1000)
    }

    override func tearDown() {
        relay.stop()
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Fixtures

    /// The waits the uploader asked for; each takes a few milliseconds.
    private final class Sleeps: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [TimeInterval] = []
        func add(_ seconds: TimeInterval) { lock.lock(); all.append(seconds); lock.unlock() }
        var values: [TimeInterval] { lock.lock(); defer { lock.unlock() }; return all }
    }

    private var queueRoot: URL { root.appendingPathComponent("uploads") }

    private func policy() -> HorizonUploadPolicy {
        var policy = HorizonUploadPolicy()
        policy.maxAttempts = 4
        policy.progressInterval = 0.01
        return policy
    }

    private func uploader(policy: HorizonUploadPolicy? = nil) -> HorizonSubmissionUploader {
        let sleeps = sleeps
        return HorizonSubmissionUploader(
          directory: queueRoot, relayURL: relay.url, policy: policy ?? self.policy(),
          sleep: { seconds in
              sleeps.add(seconds)
              try await Task.sleep(nanoseconds: 5_000_000)
          })
    }

    private func noise(width: Int, height: Int, seed: Int) throws -> PixelatedImage {
        var state = UInt64(seed + 1) &* 0x9E3779B97F4A7C15
        var pixels = (0..<(width * height * 3)).map { _ -> UInt8 in
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return UInt8((state >> 40) % 200)
        }
        let mat = pixels.withUnsafeMutableBytes {
            MatWrapper(width: width, height: height,
                       cvType: MatWrapper.cvType(forBitsPerComponent: 8, componentsPerPixel: 3),
                       bytesPerRow: width * 3, data: $0.baseAddress!, takeOwnership: true)
        }
        return try XCTUnwrap(PixelatedImage(mat: mat))
    }

    /// A submission packaged by the real builder into `staging`: one painted frame, extras
    /// sent only reduced, and an automatic mask.
    private func package(_ uploader: HorizonSubmissionUploader,
                         precision: HorizonSubmissionPrecision? = .exact,
                         interaction: Bool = false,
                         movingFrames: [Int]? = nil)
      async throws -> HorizonSubmission
    {
        let width = 48, height = 32
        let base = root.appendingPathComponent(UUID().uuidString)
        let dir = base.appendingPathComponent("shoot")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 0..<4 {
            let path = dir.appendingPathComponent("frame_\(i).png").path
            XCTAssertTrue(try noise(width: width, height: height, seed: i).mat.write(to: path))
        }
        var config = Config(outputPath: base.path, imageSequenceName: "shoot",
                            imageSequencePath: base.path, writeOutlierGroupFiles: false,
                            writeFramePreviewFiles: false,
                            writeFrameProcessedPreviewFiles: false,
                            writeFrameThumbnailFiles: false)
        config.useGPUForMerge = false
        config.tripodHeadWasMoving = movingFrames != nil
        let sequence = try ImageSequence(dirname: dir.path, supportedImageFileTypes: [".png"])
        let mask = try XCTUnwrap(PixelatedImage(mat: PixelatedImageBridge.binaryHorizonMask(
          width: Int32(width), height: Int32(height),
          horizonY: [Int?](repeating: height / 2, count: width))))
        let paintedNames = movingFrames?.map { "frame_\($0).tif" } ?? ["frame_1.tif", "reference.tiff"]
        for (directory, names) in [("horizonReference", paintedNames),
                                   ("horizonAuto", ["reference.tiff"])]
        {
            let path = "\(config.tempOutputPath)/\(directory)"
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            for name in names {
                XCTAssertTrue(mask.writeTIFFEncoding(toFilename: "\(path)/\(name)"))
            }
        }
        if interaction {
            let columns = { (row: Int) in [Int?](repeating: row, count: width) }
            HorizonInteractionStore.write(
              HorizonPaintInteraction(firstHorizonY: columns(height / 4),
                                      bandTopY: columns(2), bandBottomY: columns(height - 2)),
              to: HorizonInteractionStore.directory(
                referenceDir: URL(fileURLWithPath: "\(config.tempOutputPath)/horizonReference"),
                frameFileName: "frame_1.tif"),
              viewWidth: width, viewHeight: height, width: width, height: height)
        }
        return try await HorizonSubmissionBuilder(config: config, imageSequence: sequence).write(
          HorizonSubmissionOptions(licence: "CC0", extraFrames: 8, precision: precision),
          to: uploader.stagingDirectory)
    }

    /// Every staged file by its path in the folder.
    private func staged(_ submission: HorizonSubmission) throws -> [String: Data] {
        var out: [String: Data] = [:]
        let base = submission.directory.path
        for name in try FileManager.default.subpathsOfDirectory(atPath: base) {
            var isDirectory: ObjCBool = false
            _ = FileManager.default.fileExists(atPath: "\(base)/\(name)", isDirectory: &isDirectory)
            if !isDirectory.boolValue {
                out[name] = try Data(contentsOf: URL(fileURLWithPath: "\(base)/\(name)"))
            }
        }
        return out
    }

    private func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: queueRoot.appendingPathComponent(path).path)
    }

    private func assertRemoved(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(exists("staging/\(id)"), "staging", file: file, line: line)
        XCTAssertFalse(exists("queue/\(id).json"), "record", file: file, line: line)
        XCTAssertFalse(exists("queue/\(id).cancel"), "marker", file: file, line: line)
    }

    private func wait(_ what: String, file: StaticString = #filePath, line: UInt = #line,
                      _ condition: () async -> Bool) async throws
    {
        let deadline = Date().addingTimeInterval(30)
        while await !condition() {
            if Date() > deadline {
                XCTFail("timed out waiting for \(what)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    /// Every snapshot of one upload until its stream ends.
    private func follow(_ uploader: HorizonSubmissionUploader, _ id: String,
                        file: StaticString = #filePath, line: UInt = #line)
      async throws -> [HorizonUploadSnapshot]
    {
        let stream = await uploader.updates(id)
        let updates = try XCTUnwrap(stream, file: file, line: line)
        let reader = Task { () -> [HorizonUploadSnapshot] in
            var seen: [HorizonUploadSnapshot] = []
            for await snapshot in updates { seen.append(snapshot) }
            return seen
        }
        let timer = Task {
            try await Task.sleep(nanoseconds: 30_000_000_000)
            XCTFail("upload \(id) did not finish", file: file, line: line)
            reader.cancel()
        }
        defer { timer.cancel() }
        return await reader.value
    }

    private func last(_ uploader: HorizonSubmissionUploader, _ id: String,
                      file: StaticString = #filePath, line: UInt = #line)
      async throws -> HorizonUploadSnapshot
    {
        let all = try await follow(uploader, id, file: file, line: line)
        return try XCTUnwrap(all.last, file: file, line: line)
    }

    private let anyPart = "/v1/submissions/[0-9a-f]+/files/\\d+/parts/\\d+"
    private let anyID = "/v1/submissions/[0-9a-f]+"

    /// Every PUT was for a part the relay did not have, apart from `refused` that failed.
    private func assertNothingResent(refused: Int = 0,
                                     file: StaticString = #filePath, line: UInt = #line)
    {
        XCTAssertEqual(relay.count("PUT", anyPart), relay.stored.count + refused,
                       file: file, line: line)
    }

    // MARK: - Completion

    func testAPackagedSubmissionArrivesWhole() async throws {
        let uploader = uploader()
        let submission = try await package(uploader)
        let files = try staged(submission)
        XCTAssertTrue(files.keys.contains { $0.hasPrefix("frames-reduced/") })
        XCTAssertTrue(files.keys.contains { $0.hasPrefix("auto-masks/") })

        let first = try await uploader.enqueue(submission)
        XCTAssertEqual(first.uploadID, submission.id)
        let seen = try await follow(uploader, submission.id)
        let done = try XCTUnwrap(seen.last)

        XCTAssertEqual(done.state, .complete, "\(done)")
        let relayID = try XCTUnwrap(relay.ids.first)
        XCTAssertEqual(done.submissionID, relayID)
        XCTAssertEqual(done.issueURL, "https://example.invalid/issues/\(relayID)")
        XCTAssertEqual(done.bytesSent, done.bytesTotal)
        XCTAssertEqual(seen.map(\.bytesSent), seen.map(\.bytesSent).sorted())

        let received = try XCTUnwrap(relay.submission(relayID))
        XCTAssertEqual(received.state, "complete")
        XCTAssertEqual(received.json["id"] as? String, submission.id)
        // everything but submission.json, the overlay under the relay's name for it
        var expected = files
        expected["submission.json"] = nil
        expected["thumbnail.jpg"] = expected.removeValue(forKey: "overlay.jpg")
        XCTAssertEqual(Set(received.files.map(\.path)), Set(expected.keys))
        XCTAssertGreaterThan(relay.stored.count, received.files.count, "nothing took two parts")
        for (index, entry) in received.files.enumerated() {
            let data = relay.contents(relayID, index)
            XCTAssertEqual(data, expected[entry.path], entry.path)
            XCTAssertEqual(data.count, entry.size, entry.path)
            XCTAssertEqual(HorizonSubmissionBuilder.sha256Hex(data), entry.sha256, entry.path)
        }
        XCTAssertEqual(done.bytesTotal, expected.values.reduce(0) { $0 + $1.count })
        assertNothingResent()
        XCTAssertFalse(exists("staging/\(submission.id)"))
        // the record stays, so a later launch still knows how it ended
        let later = await self.uploader().snapshot(submission.id)
        XCTAssertEqual(later?.state, .complete)
        XCTAssertEqual(later?.issueURL, done.issueURL)
    }

    /// One horizon per mask sent, read back from the record by a later run.
    func testSnapshotsSayHowManyHorizonsAreSent() async throws {
        for (painted, count) in [(nil, 1), ([1, 2, 3], 3)] as [([Int]?, Int)] {
            let first = uploader()
            let submission = try await package(first, movingFrames: painted)
            let queued = try await first.enqueue(submission)
            XCTAssertEqual(queued.horizonCount, count)
            let done = try await last(first, submission.id)
            XCTAssertEqual(done.state, .complete, "\(done)")
            XCTAssertEqual(done.horizonCount, count)
            let later = await uploader().snapshot(submission.id)
            XCTAssertEqual(later?.horizonCount, count)
        }
    }

    func testEveryInteractionFileIsSent() async throws {
        let uploader = uploader()
        let submission = try await package(uploader, interaction: true)
        let interaction = try staged(submission).filter { $0.key.hasPrefix("interaction/") }
        XCTAssertEqual(interaction.keys.sorted(),
                       ["interaction/frame_1-band.tif", "interaction/frame_1-first.tif"])

        _ = try await uploader.enqueue(submission)
        let done = try await last(uploader, submission.id)

        XCTAssertEqual(done.state, .complete, "\(done)")
        let relayID = try XCTUnwrap(relay.ids.first)
        let received = try XCTUnwrap(relay.submission(relayID))
        for (path, data) in interaction {
            let index = try XCTUnwrap(received.files.firstIndex { $0.path == path }, path)
            XCTAssertEqual(relay.contents(relayID, index), data, path)
        }
    }

    // MARK: - Resume and retry

    func testAnInterruptedUploadResumesWithoutResendingParts() async throws {
        let first = uploader()
        let submission = try await package(first)
        // three parts get through, then the network goes
        relay.inject(.drop, "PUT", anyPart, after: 3, times: 1000)
        try await first.enqueue(submission)
        let stopped = try await last(first, submission.id)

        XCTAssertEqual(stopped.state, .failed, "\(stopped)")
        XCTAssertEqual(stopped.errorCode, "network")
        XCTAssertEqual(relay.stored.count, 3)
        XCTAssertEqual(stopped.bytesSent,
                       relay.stored.reduce(0) { total, key in
                           let k = key.split(separator: "/").map(String.init)
                           return total + (relay.submission(k[0])?.parts["\(k[1])/\(k[2])"]?.count ?? 0)
                       })
        XCTAssertTrue(exists("staging/\(submission.id)"))
        let attempts = relay.count("PUT", anyPart)
        let received = Set(relay.stored)

        relay.clearFaults()
        let second = uploader()
        await second.resumePending()
        let done = try await last(second, submission.id)

        XCTAssertEqual(done.state, .complete, "\(done)")
        XCTAssertEqual(relay.ids.count, 1, "it was created again")
        let relayID = relay.ids[0]
        let total = relay.stored.count
        // after the resume: one PUT for each part that was missing, none for the others
        let resent = relay.requests.filter { $0.hasPrefix("PUT") }.dropFirst(attempts)
        XCTAssertEqual(resent.count, total - received.count)
        for key in received {
            let k = key.split(separator: "/")
            XCTAssertFalse(resent.contains("PUT /v1/submissions/\(relayID)/files/\(k[1])/parts/\(k[2])"),
                           "\(key) was sent again")
        }
    }

    func testBadGatewaysAndDroppedConnectionsAreRetried() async throws {
        let uploader = uploader()
        let submission = try await package(uploader)
        relay.inject(.status(502, "github"), "POST", "/v1/submissions")
        relay.inject(.status(502, "github"), "PUT", anyPart)
        relay.inject(.drop, "PUT", anyPart, after: 1)
        // kept by the relay, the answer lost
        relay.inject(.dropAfter, "PUT", anyPart, after: 2)
        relay.inject(.status(409, "retry"), "PUT", anyPart, after: 3)
        relay.inject(.drop, "GET", "\(anyID)/parts")
        relay.inject(.status(500, "internal"), "POST", "\(anyID)/complete")
        relay.inject(.dropAfter, "POST", "\(anyID)/complete")
        try await uploader.enqueue(submission)
        let done = try await last(uploader, submission.id)

        XCTAssertEqual(done.state, .complete, "\(done)")
        XCTAssertEqual(relay.count("POST", "/v1/submissions"), 2)
        XCTAssertEqual(relay.ids.count, 1)
        // each of the three refused or lost bodies cost one more PUT; the kept one none
        assertNothingResent(refused: 3)
        XCTAssertEqual(sleeps.values.first, 2)
    }

    func testFailuresInARowBackOffAndGiveUp() async throws {
        var policy = policy()
        policy.maxAttempts = 5
        policy.maxDelay = 5
        policy.pollDelay = 100
        let uploader = uploader(policy: policy)
        let submission = try await package(uploader)
        relay.inject(.status(502, "github"), "PUT", anyPart, times: 1000)
        try await uploader.enqueue(submission)
        let stopped = try await last(uploader, submission.id)

        XCTAssertEqual(stopped.state, .failed)
        XCTAssertEqual(stopped.errorCode, "github")
        XCTAssertTrue(stopped.retryable)
        XCTAssertEqual(relay.count("PUT", anyPart), 5)
        XCTAssertEqual(sleeps.values, [2, 4, 5, 5])
        XCTAssertEqual(relay.count("DELETE"), 0, "it can still be resumed")
    }

    func testAPartTheRelayAcceptsButNeverRecordsGivesUp() async throws {
        var policy = policy()
        policy.pollDelay = 100
        let uploader = uploader(policy: policy)
        let submission = try await package(uploader)
        let part = "\(anyID)/files/0/parts/0"
        relay.inject(.forget, "PUT", part, times: 1000)
        try await uploader.enqueue(submission)
        let stopped = try await last(uploader, submission.id)

        XCTAssertEqual(stopped.state, .failed)
        XCTAssertEqual(stopped.errorCode, "incomplete")
        XCTAssertTrue(stopped.retryable)
        XCTAssertEqual(relay.count("PUT", part), 4)
        XCTAssertEqual(relay.count("POST", "\(anyID)/complete"), 4)
        XCTAssertEqual(sleeps.values, [2, 4, 8])
        XCTAssertEqual(relay.count("DELETE"), 0, "it can still be resumed")
    }

    // MARK: - Cancel

    func testCancelInTheMiddleOfAPart() async throws {
        let uploader = uploader()
        let submission = try await package(uploader)
        let held = DispatchSemaphore(value: 0)
        defer { held.signal() }
        relay.inject(.hold(held), "PUT", anyPart, after: 2)
        try await uploader.enqueue(submission)
        try await wait("the third part") { relay.count("PUT", anyPart) == 3 }
        let following = await uploader.updates(submission.id)
        let updates = try XCTUnwrap(following)

        let result = try await uploader.cancel(submission.id)

        XCTAssertEqual(result.state, .cancelled)
        var states: [HorizonUploadState] = []
        for await snapshot in updates { states.append(snapshot.state) }
        XCTAssertEqual(states.last, .cancelled)
        XCTAssertEqual(relay.count("DELETE", anyID), 1)
        XCTAssertEqual(relay.submission(relay.ids[0])?.state, "aborted")
        assertRemoved(submission.id)
        let requests = relay.requests.count
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(relay.requests.count, requests, "requests after the cancel")
        let again = try await uploader.cancel(submission.id)
        XCTAssertEqual(again.state, .cancelled)
    }

    func testCancelWhileTheCreateIsInFlight() async throws {
        let uploader = uploader()
        let submission = try await package(uploader)
        let held = DispatchSemaphore(value: 0)
        relay.inject(.hold(held), "POST", "/v1/submissions")
        try await uploader.enqueue(submission)
        try await wait("the create") { relay.count("POST") == 1 }

        let cancelling = Task { try await uploader.cancel(submission.id) }
        try await wait("the cancel") {
            await uploader.snapshot(submission.id)?.state == .cancelling
        }
        XCTAssertEqual(relay.count("DELETE"), 0, "there is no id to delete yet")
        held.signal()
        let result = try await cancelling.value

        XCTAssertEqual(result.state, .cancelled)
        XCTAssertEqual(relay.requests,
                       ["POST /v1/submissions", "DELETE /v1/submissions/\(relay.ids[0])"])
        assertRemoved(submission.id)
    }

    func testADeleteThatCannotBeSentIsFinishedLater() async throws {
        let first = uploader()
        let submission = try await package(first)
        let held = DispatchSemaphore(value: 0)
        defer { held.signal() }
        relay.inject(.hold(held), "PUT", anyPart)
        relay.inject(.status(502, "github"), "DELETE", anyID, times: 3)
        try await first.enqueue(submission)
        try await wait("the first part") { relay.count("PUT", anyPart) == 1 }

        let result = try await first.cancel(submission.id)

        XCTAssertEqual(result.state, .cancelling)
        XCTAssertEqual(relay.count("DELETE", anyID), 3)
        XCTAssertFalse(exists("staging/\(submission.id)"))
        XCTAssertTrue(exists("queue/\(submission.id).json"))
        // nothing here is going to move it, so its stream ends
        let ended = try await last(first, submission.id)
        XCTAssertEqual(ended.state, .cancelling)

        let second = uploader()
        await second.resumePending()
        let done = try await last(second, submission.id)

        XCTAssertEqual(done.state, .cancelled)
        XCTAssertEqual(relay.count("DELETE", anyID), 4)
        XCTAssertEqual(relay.submission(relay.ids[0])?.state, "aborted")
        assertRemoved(submission.id)
    }

    func testCancelOfAnUploadAnotherUploaderIsSending() async throws {
        let sender = uploader()
        let submission = try await package(sender)
        let held = DispatchSemaphore(value: 0)
        defer { held.signal() }
        relay.inject(.hold(held), "PUT", anyPart)
        try await sender.enqueue(submission)
        try await wait("the first part") { relay.count("PUT", anyPart) == 1 }

        let asked = try await uploader().cancel(submission.id)

        XCTAssertEqual(asked.state, .cancelling)
        try await wait("the sender to cancel") {
            await sender.snapshot(submission.id)?.state == .cancelled
        }
        try await wait("the files to go") { !exists("queue/\(submission.id).json") }
        XCTAssertEqual(relay.count("PUT", anyPart), 1)
        XCTAssertEqual(relay.count("DELETE", anyID), 1)
        assertRemoved(submission.id)
    }

    func testCancelOfAFinishedUploadSaysSoAndAnUnknownOneThrows() async throws {
        let uploader = uploader()
        let submission = try await package(uploader)
        try await uploader.enqueue(submission)
        _ = try await last(uploader, submission.id)

        let result = try await uploader.cancel(submission.id)
        XCTAssertEqual(result.state, .complete)
        XCTAssertEqual(relay.count("DELETE"), 0)
        for id in [UUID().uuidString.lowercased(), "../../etc"] {
            do {
                try await uploader.cancel(id)
                XCTFail("cancelled \(id)")
            } catch {
                XCTAssertEqual(error as? HorizonUploadError, .unknownUpload(id))
            }
            let updates = await uploader.updates(id)
            XCTAssertNil(updates)
        }
    }

    func testACancelThatFindsTheSubmissionCompleteReportsComplete() async throws {
        let uploader = uploader()
        let submission = try await package(uploader)
        let held = DispatchSemaphore(value: 0)
        defer { held.signal() }
        // the relay completes it, but the answer is slow
        relay.inject(.dropAfter, "POST", "\(anyID)/complete")
        relay.inject(.hold(held), "GET", "\(anyID)/parts", after: 1)
        try await uploader.enqueue(submission)
        try await wait("the second look") { relay.count("GET", "\(anyID)/parts") == 2 }

        let result = try await uploader.cancel(submission.id)

        XCTAssertEqual(result.state, .complete)
        XCTAssertNotNil(result.issueURL)
        XCTAssertFalse(exists("staging/\(submission.id)"))
    }

    // MARK: - Errors

    func testAnExpiredSubmissionIsStartedAgain() async throws {
        let uploader = uploader()
        let submission = try await package(uploader)
        relay.inject(.status(410, "expired"), "PUT", anyPart, after: 2)
        try await uploader.enqueue(submission)
        let done = try await last(uploader, submission.id)

        XCTAssertEqual(done.state, .complete, "\(done)")
        XCTAssertEqual(relay.ids.count, 2)
        XCTAssertEqual(done.submissionID, relay.ids[1])
        XCTAssertEqual(relay.submission(relay.ids[1])?.state, "complete")
    }

    func testItIsNotStartedAgainForEver() async throws {
        let uploader = uploader()
        let submission = try await package(uploader)
        relay.inject(.status(404, "not_found"), "GET", "\(anyID)/parts", times: 1000)
        try await uploader.enqueue(submission)
        let done = try await last(uploader, submission.id)

        XCTAssertEqual(done.state, .failed)
        XCTAssertEqual(done.errorCode, "not_found")
        XCTAssertEqual(relay.ids.count, 3)
    }

    func testALimitIsWaitedOut() async throws {
        var policy = policy()
        policy.limitDelay = 12
        let uploader = uploader(policy: policy)
        let submission = try await package(uploader)
        relay.inject(.status(429, "daily_limit"), "POST", "/v1/submissions", times: 2)
        try await uploader.enqueue(submission)
        let seen = try await follow(uploader, submission.id)

        XCTAssertEqual(seen.last?.state, .complete)
        XCTAssertTrue(seen.contains { $0.state == .waiting && $0.errorCode == "daily_limit" })
        XCTAssertNil(seen.last?.errorCode)
        XCTAssertEqual(sleeps.values, [5, 5, 2, 5, 5, 2])
    }

    func testAWaitingUploadGivesWayToTheOneTheRelayHasOpen() async throws {
        relay.oneOpenAtATime = true
        let uploader = uploader()
        let older = try await package(uploader)
        let newer = try await package(uploader)
        relay.inject(.drop, "PUT", anyPart, times: 4)
        try await uploader.enqueue(older)
        let stopped = try await last(uploader, older.id)
        XCTAssertEqual(stopped.state, .failed)

        try await uploader.enqueue(newer)
        try await wait("the wait") { await uploader.snapshot(newer.id)?.state == .waiting }
        await uploader.resumePending()

        let first = try await last(uploader, older.id)
        let second = try await last(uploader, newer.id)
        XCTAssertEqual(first.state, .complete, "\(first)")
        XCTAssertEqual(second.state, .complete, "\(second)")
        XCTAssertEqual(first.submissionID, relay.ids.first)
        assertNothingResent(refused: 4)
    }

    func testAPermanentErrorFailsWithTheRelaysCode() async throws {
        for (status, code) in [(413, "part_too_large"), (400, "wrong_length"), (410, "aborted")] {
            relay.clearFaults()
            let before = (relay.count("PUT", anyPart), relay.count("DELETE"))
            let uploader = uploader()
            let submission = try await package(uploader)
            relay.inject(.status(status, code), "PUT", anyPart)
            try await uploader.enqueue(submission)
            let done = try await last(uploader, submission.id)

            XCTAssertEqual(done.state, .failed, code)
            XCTAssertEqual(done.errorCode, code)
            XCTAssertFalse(done.retryable, code)
            XCTAssertEqual(relay.count("PUT", anyPart), before.0 + 1, code)
            XCTAssertEqual(relay.count("DELETE"), before.1 + 1, "the slot is freed")
            // not tried again by itself, and cancel clears it away
            await uploader.resumePending()
            let still = await uploader.snapshot(submission.id)
            XCTAssertEqual(still?.state, .failed)
            let cancelled = try await uploader.cancel(submission.id)
            XCTAssertEqual(cancelled.state, .cancelled)
            assertRemoved(submission.id)
        }
    }

    func testAMissingFileFails() async throws {
        let uploader = uploader()
        let submission = try await package(uploader)
        let held = DispatchSemaphore(value: 0)
        relay.inject(.hold(held), "POST", "/v1/submissions")
        try await uploader.enqueue(submission)
        try await wait("the create") { relay.count("POST") == 1 }
        try FileManager.default.removeItem(
          at: submission.directory.appendingPathComponent("overlay.jpg"))
        held.signal()
        let done = try await last(uploader, submission.id)

        XCTAssertEqual(done.state, .failed)
        XCTAssertEqual(done.errorCode, "local_file")
    }

    func testAnUnconfiguredRelayRefuses() async throws {
        let uploader = HorizonSubmissionUploader(directory: queueRoot, relayURL: nil)
        XCTAssertFalse(uploader.isConfigured)
        let submission = try await package(uploader)
        do {
            try await uploader.enqueue(submission)
            XCTFail("queued with no relay")
        } catch {
            XCTAssertEqual(error as? HorizonUploadError, .relayNotConfigured)
        }
        XCTAssertFalse(exists("queue/\(submission.id).json"))
    }

    func testTheRelayAddressComesFromTheEnvironment() {
        XCTAssertEqual(
          HorizonRelay.baseURL(environment: [:])?.absoluteString, HorizonRelay.defaultBaseURL)
        XCTAssertEqual(HorizonRelay.defaultBaseURL.hasPrefix("https://"), true)
        XCTAssertNil(HorizonRelay.baseURL(environment: [HorizonRelay.environmentKey: "relay"]))
        XCTAssertNil(HorizonRelay.baseURL(environment: [HorizonRelay.environmentKey: "file:///x"]))
        XCTAssertEqual(
          HorizonRelay.baseURL(
            environment: [HorizonRelay.environmentKey: "http://127.0.0.1:9"])?.absoluteString,
          "http://127.0.0.1:9")
        XCTAssertEqual(
          HorizonSubmissionUploader.defaultDirectory(
            environment: [HorizonSubmissionUploader.directoryEnvironmentKey: "/tmp/u"]).path,
          "/tmp/u")
    }

    func testASubmissionWithoutAPrecisionOrOutsideStagingIsRefused() async throws {
        let uploader = uploader()
        let unsure = try await package(uploader, precision: nil)
        do {
            try await uploader.enqueue(unsure)
            XCTFail("queued without a precision")
        } catch {
            XCTAssertEqual(error as? HorizonUploadError, .missingPrecision)
        }
        let elsewhere = HorizonSubmission(id: UUID().uuidString.lowercased(), directory: root)
        do {
            try await uploader.enqueue(elsewhere)
            XCTFail("queued a folder outside staging")
        } catch {
            XCTAssertEqual(error as? HorizonUploadError, .notStaged)
        }
        XCTAssertEqual(relay.requests, [])
    }

    // MARK: - Sharing the folder

    func testTwoUploadersOnOneFolderDoNotBothSend() async throws {
        let first = uploader()
        let submission = try await package(first)
        let held = DispatchSemaphore(value: 0)
        relay.inject(.hold(held), "PUT", anyPart)
        try await first.enqueue(submission)
        try await wait("the first part") { relay.count("PUT", anyPart) == 1 }

        let second = uploader()
        await second.resumePending()
        let stream = await second.updates(submission.id)
        let mirrored = try XCTUnwrap(stream)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(relay.count("PUT", anyPart), 1)
        XCTAssertEqual(relay.count("GET"), 1)
        held.signal()

        var states: [HorizonUploadState] = []
        for await snapshot in mirrored { states.append(snapshot.state) }
        XCTAssertEqual(states.last, .complete)
        let done = try await last(first, submission.id)
        XCTAssertEqual(done.state, .complete)
        XCTAssertEqual(relay.ids.count, 1)
        assertNothingResent()
    }

    func testTheStreamOfEveryUploadEndsWhenNoneIsActive() async throws {
        let relay = relay!
        let uploader = uploader()
        let none = await uploader.updates()
        for await snapshot in none { XCTFail("\(snapshot)") }
        let one = try await package(uploader)
        let two = try await package(uploader)
        try await uploader.enqueue(one)
        try await uploader.enqueue(two)

        let updates = await uploader.updates()
        let reader = Task { () -> [String: HorizonUploadState] in
            var seen: [String: HorizonUploadState] = [:]
            for await snapshot in updates { seen[snapshot.uploadID] = snapshot.state }
            return seen
        }
        let timer = Task {
            try await Task.sleep(nanoseconds: 30_000_000_000)
            XCTFail("the stream did not end; the relay was last asked: \(relay.requests.suffix(20))")
            reader.cancel()
        }
        defer { timer.cancel() }
        let final = await reader.value

        XCTAssertEqual(final, [one.id: .complete, two.id: .complete])
    }

    /// The next relay's socket gets the stopped one's descriptor number.  A stopped relay whose
    /// accept thread had not run yet used to accept on it, and answer requests from its own
    /// state: the upload above then looped for ever.
    func testAStoppedStubRelayLeavesTheNextOneAlone() async throws {
        let session = URLSession(configuration: .ephemeral)
        // kept alive, as XCTest keeps every test case and so its relay
        var stopped: [HorizonStubRelay] = []
        for round in 0..<300 {
            let old = try HorizonStubRelay()
            old.stop()
            stopped.append(old)
            let next = try HorizonStubRelay()
            defer { next.stop() }
            let client = HorizonRelayClient(baseURL: next.url, session: session)
            for _ in 0..<4 { _ = try? await client.parts("0000000000000001") }
            XCTAssertEqual(next.requests.count, 4, "round \(round)")
            if next.requests.count != 4 { break }
        }
    }

    func testUnclaimedStagingFoldersAreTidiedAfterADay() async throws {
        let uploader = uploader()
        let old = uploader.stagingDirectory.appendingPathComponent(UUID().uuidString.lowercased())
        let new = uploader.stagingDirectory.appendingPathComponent(UUID().uuidString.lowercased())
        for folder in [old, new] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try FileManager.default.setAttributes(
          [.modificationDate: Date().addingTimeInterval(-25 * 3600)], ofItemAtPath: old.path)

        await uploader.resumePending()

        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: new.path))
    }
}

#endif
