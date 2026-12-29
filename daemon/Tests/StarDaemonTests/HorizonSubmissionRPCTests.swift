import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Foundation
import StarCppBridge
import StarCore
import StarDaemonMessages
import SwiftProtobuf
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

#if canImport(Darwin) || canImport(Glibc)

/// `Horizon.EstimateSubmission`, `StartSubmission`, `SubmissionProgress` and `CancelSubmission`,
/// through a spawned `stard` against a stub relay.  The daemon is given an upload folder and a
/// relay of its own: never the user's queue, never the network.  The uploader's behaviour is
/// tested in StarCore (`HorizonSubmissionUploaderTests`).
final class HorizonSubmissionRPCTests: XCTestCase {

    private var scratch: String!
    private var relay: StubRelay!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
          .appendingPathComponent("stard-horizon-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        relay = try StubRelay()
    }

    override func tearDownWithError() throws {
        relay?.stop()
        if let scratch { try? FileManager.default.removeItem(atPath: scratch) }
    }

    func testAStoppedStubRelayLeavesTheNextOneAlone() async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var stopped: [StubRelay] = []
        for round in 0..<300 {
            let old = try StubRelay()
            old.stop()
            stopped.append(old)
            let next = try StubRelay()
            defer { next.stop() }
            for _ in 0..<4 {
                let request = URLRequest(url: try XCTUnwrap(URL(string: next.url + "/v1/submissions/0000000000000001")), timeoutInterval: 10)
                _ = try? await session.data(for: request)
            }
            XCTAssertEqual(next.requests.count, 4, "round \(round)")
            if next.requests.count != 4 { break }
        }
    }

    func testEstimateStartProgressAndCancel() async throws {
        let daemon = try launch()
        defer { daemon.terminate() }
        let session = try await open(daemon)
        var options = Star_V1_HorizonSubmissionOptions()
        options.licence = "CC0"
        options.tags = ["test"]

        var estimate = Star_V1_EstimateHorizonSubmissionRequest()
        estimate.sessionID = "nobody"
        estimate.options = options
        await assertError(404) {
            let _: Star_V1_EstimateHorizonSubmissionResponse =
              try await daemon.call(method: "Horizon.EstimateSubmission", request: estimate)
        }
        estimate.sessionID = session
        // nothing painted yet
        await assertError(422) {
            let _: Star_V1_EstimateHorizonSubmissionResponse =
              try await daemon.call(method: "Horizon.EstimateSubmission", request: estimate)
        }

        // Horizon.GetAutomatic: nothing kept yet, and there is a relay to send to
        var automatic = Star_V1_GetAutomaticHorizonRequest()
        automatic.sessionID = "nobody"
        await assertError(404) {
            let _: Star_V1_GetAutomaticHorizonResponse =
              try await daemon.call(method: "Horizon.GetAutomatic", request: automatic)
        }
        automatic.sessionID = session
        automatic.frameIndex = 99
        await assertError(404) {
            let _: Star_V1_GetAutomaticHorizonResponse =
              try await daemon.call(method: "Horizon.GetAutomatic", request: automatic)
        }
        automatic.frameIndex = 1
        let none: Star_V1_GetAutomaticHorizonResponse =
          try await daemon.call(method: "Horizon.GetAutomatic", request: automatic)
        XCTAssertFalse(none.exists)
        XCTAssertTrue(none.canSubmit)
        XCTAssertEqual(none.columns.horizonY, [])

        let referenceMask = try await paint(daemon, session)

        // what the app had before the painting, planted where StarCore keeps it, read at half size
        try plantAutomatic(beside: referenceMask, row: 6)
        automatic.spaceWidth = 16
        automatic.spaceHeight = 12
        let kept: Star_V1_GetAutomaticHorizonResponse =
          try await daemon.call(method: "Horizon.GetAutomatic", request: automatic)
        XCTAssertTrue(kept.exists)
        XCTAssertEqual(kept.columns.spaceWidth, 16)
        XCTAssertEqual(kept.columns.spaceHeight, 12)
        XCTAssertEqual(kept.columns.horizonY, [Int32](repeating: 3, count: 16))

        estimate.options.extraFrames = 1
        let one: Star_V1_EstimateHorizonSubmissionResponse =
          try await daemon.call(method: "Horizon.EstimateSubmission", request: estimate)
        XCTAssertEqual(one.extraFrames, [0])

        estimate.options.extraFrames = 8
        let plan: Star_V1_EstimateHorizonSubmissionResponse =
          try await daemon.call(method: "Horizon.EstimateSubmission", request: estimate)
        XCTAssertEqual(plan.maskedFrames, [1])
        XCTAssertEqual(plan.extraFrames, [0, 2])
        XCTAssertGreaterThan(plan.estimatedBytes, 0)

        var start = Star_V1_StartHorizonSubmissionRequest()
        start.sessionID = session
        start.options = options
        // no precision said
        await assertError(422) {
            let _: Star_V1_StartHorizonSubmissionResponse =
              try await daemon.call(method: "Horizon.StartSubmission", request: start)
        }
        start.options.precision = .approximate
        let started: Star_V1_StartHorizonSubmissionResponse =
          try await daemon.call(method: "Horizon.StartSubmission", request: start)
        XCTAssertNotNil(UUID(uuidString: started.uploadID))

        let events = try await progress(daemon, started.uploadID)
        let done = try XCTUnwrap(events.last)
        XCTAssertEqual(done.state, .complete, "\(done)")
        XCTAssertEqual(done.uploadID, started.uploadID)
        XCTAssertEqual(done.submissionID, StubRelay.id(1))
        XCTAssertEqual(done.issueURL, "https://example.invalid/issues/1")
        XCTAssertEqual(done.errorCode, "")
        XCTAssertGreaterThan(done.bytesTotal, 0)
        XCTAssertEqual(done.bytesSent, done.bytesTotal)
        XCTAssertEqual(done.horizonCount, 1)
        XCTAssertEqual(relay.bytesReceived, Int(done.bytesTotal))
        XCTAssertEqual(relay.precisions, ["approximate"])
        // what `paint` sent with the horizon is in the packaged submission
        XCTAssertEqual(relay.interactions, [["frame_1.tif combined-band \(Config.latestVersion)"]])

        // a second upload, stopped in the middle of its first part
        relay.holdParts()
        let second: Star_V1_StartHorizonSubmissionResponse =
          try await daemon.call(method: "Horizon.StartSubmission", request: start)
        let deadline = Date().addingTimeInterval(30)
        while !relay.requests.contains(where: {
                  $0.hasPrefix("PUT /v1/submissions/\(StubRelay.id(2))/")
              })
        {
            guard Date() < deadline else { return XCTFail("no part was sent: \(relay.requests)") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        var cancel = Star_V1_CancelHorizonSubmissionRequest()
        cancel.uploadID = second.uploadID
        let cancelled: Star_V1_CancelHorizonSubmissionResponse =
          try await daemon.call(method: "Horizon.CancelSubmission", request: cancel)
        XCTAssertEqual(cancelled.state, .cancelled)
        XCTAssertTrue(relay.requests.contains("DELETE /v1/submissions/\(StubRelay.id(2))"))
        relay.releaseParts()
        let left = try FileManager.default.contentsOfDirectory(atPath: "\(uploads)/staging")
        XCTAssertEqual(left, [])

        // every upload: only the finished one is still known
        let all = try await progress(daemon, "")
        XCTAssertEqual(Set(all.filter { $0.state == .complete }.map(\.uploadID)), [started.uploadID])
        XCTAssertTrue(all.allSatisfy { $0.state == .complete || $0.state == .cancelled }, "\(all)")

        cancel.uploadID = UUID().uuidString.lowercased()
        await assertError(404) {
            let _: Star_V1_CancelHorizonSubmissionResponse =
              try await daemon.call(method: "Horizon.CancelSubmission", request: cancel)
        }
        var unknown = Star_V1_HorizonSubmissionProgressRequest()
        unknown.uploadID = cancel.uploadID
        let result = try await daemon.stream(method: "Horizon.SubmissionProgress", request: unknown)
        XCTAssertEqual(result.failure?.code, 404)
    }

    /// `frames` and `frame_details` of a moving sequence reach the packager.
    func testChosenFramesAndTheirDetailsReachThePackager() async throws {
        let daemon = try launch()
        defer { daemon.terminate() }
        let session = try await open(daemon, moving: true)
        for frame in 0..<3 { try await paint(daemon, session, frame: Int32(frame)) }

        var estimate = Star_V1_EstimateHorizonSubmissionRequest()
        estimate.sessionID = session
        estimate.options.licence = "CC0"
        let all: Star_V1_EstimateHorizonSubmissionResponse =
          try await daemon.call(method: "Horizon.EstimateSubmission", request: estimate)
        XCTAssertEqual(all.maskedFrames, [0, 1, 2])
        estimate.options.frames = [2, 0]
        let some: Star_V1_EstimateHorizonSubmissionResponse =
          try await daemon.call(method: "Horizon.EstimateSubmission", request: estimate)
        XCTAssertEqual(some.maskedFrames, [0, 2])
        XCTAssertLessThan(some.estimatedBytes, all.estimatedBytes)

        var start = Star_V1_StartHorizonSubmissionRequest()
        start.sessionID = session
        start.options = estimate.options
        start.options.precision = .exact
        start.options.tags = ["snow"]
        var first = Star_V1_HorizonSubmissionFrameDetails()
        first.frameIndex = 2
        first.precision = .exact
        first.tags = ["water"]
        var last = first
        last.precision = .approximate
        last.tags = ["moon"]
        start.options.frameDetails = [first, last]
        let started: Star_V1_StartHorizonSubmissionResponse =
          try await daemon.call(method: "Horizon.StartSubmission", request: start)
        let events = try await progress(daemon, started.uploadID)
        XCTAssertEqual(events.last?.state, .complete, "\(events)")
        XCTAssertEqual(relay.precisions, ["approximate"])
        XCTAssertEqual(relay.masks, [["frame_0.tif exact snow", "frame_2.tif approximate moon"]])
    }

    /// A painted horizon that cannot be written is answered with an error, not a success.
    func testSetReferenceIntoAReadOnlyFolderIsAnError() async throws {
        try XCTSkipIf(getuid() == 0, "root writes into a read-only folder")
        let daemon = try launch()
        defer { daemon.terminate() }
        let session = try await open(daemon)
        let mask = try await paint(daemon, session)
        let directory = (mask as NSString).deletingLastPathComponent
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory) }

        do {
            _ = try await paint(daemon, session)
            XCTFail("the save reported success")
        } catch DaemonProcess.DaemonDriverError.remoteError(let message, _) {
            XCTAssertTrue(message.contains(directory), message)
        }
    }

    /// `Horizon.ComputeInBand` with wrong sizes is answered with an error, and the daemon and its
    /// session go on working.
    func testMalformedComputeInBandIsAnErrorAndTheDaemonKeepsRunning() async throws {
        let daemon = try launch()
        defer { daemon.terminate() }
        let session = try await open(daemon)

        func request(_ method: Star_V1_HorizonBandMethod) -> Star_V1_ComputeHorizonInBandRequest {
            var request = Star_V1_ComputeHorizonInBandRequest()
            request.sessionID = session
            request.frameIndex = 1
            request.method = method
            request.spaceWidth = 32
            request.spaceHeight = 24
            request.topBoundaryY = [Int32](repeating: 6, count: 32)
            request.bottomBoundaryY = [Int32](repeating: 20, count: 32)
            return request
        }

        for method in [Star_V1_HorizonBandMethod.combinedSiox, .randomWalker] {
            var empty = request(method)
            empty.topBoundaryY = []
            empty.bottomBoundaryY = []
            var short = request(method)
            short.bottomBoundaryY = [20]
            var shortCeiling = request(method)
            shortCeiling.knownGroundCeilingY = [-1]
            var negativeWidth = request(method)
            negativeWidth.spaceWidth = -1
            var noHeight = request(method)
            noHeight.spaceHeight = 0

            for bad in [empty, short, shortCeiling, negativeWidth, noHeight] {
                do {
                    let _: Star_V1_ComputeHorizonInBandResponse =
                      try await daemon.call(method: "Horizon.ComputeInBand", request: bad)
                    XCTFail("accepted \(bad)")
                } catch DaemonProcess.DaemonDriverError.remoteError {}
            }

            let response: Star_V1_ComputeHorizonInBandResponse =
              try await daemon.call(method: "Horizon.ComputeInBand", request: request(method))
            XCTAssertEqual(response.columns.horizonY.count, 32)
        }
    }

    // MARK: - Harness

    private var uploads: String { "\(scratch!)/uploads" }

    private func launch() throws -> DaemonProcess {
        let binary = DaemonIntegrationTests.stardPath
        // `swift test` builds stard, so a missing binary is a fault rather than a reason to skip
        XCTAssertTrue(FileManager.default.fileExists(atPath: binary), binary)
        var environment = ProcessInfo.processInfo.environment
        environment["STAR_HORIZON_RELAY_URL"] = relay.url
        environment["STAR_HORIZON_UPLOAD_DIR"] = uploads
        environment["STAR_RUN_MARKER_DIR"] = "\(scratch!)/runs"
        environment["STAR_USE_GPU_FOR_MERGE"] = "0"
        return try DaemonProcess(binaryPath: binary, scratchDir: scratch,
                                 environment: environment)
    }

    private func open(_ daemon: DaemonProcess, moving: Bool = false) async throws -> String {
        let dir = "\(scratch!)/seq"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let width = 32, height = 24
        for n in 0..<3 {
            var pixels = (0..<(width * height * 3)).map { UInt8(($0 * 7 + n) % 200) }
            let mat = pixels.withUnsafeMutableBytes {
                MatWrapper(width: width, height: height,
                           cvType: MatWrapper.cvType(forBitsPerComponent: 8, componentsPerPixel: 3),
                           bytesPerRow: width * 3, data: $0.baseAddress!, takeOwnership: true)
            }
            XCTAssertTrue(mat.write(to: "\(dir)/frame_\(n).tif"))
        }
        var hello = Star_V1_HelloRequest()
        hello.clientVersion = "horizon-submission-tests"
        let _: Star_V1_HelloResponse = try await daemon.call(method: "Daemon.Hello", request: hello)
        var request = Star_V1_OpenSequenceRequest()
        request.sequenceDir = dir
        if moving { request.initialConfig.tripodHeadWasMoving = true }
        let info: Star_V1_SessionInfo =
          try await daemon.call(method: "Session.OpenSequence", request: request)
        XCTAssertEqual(info.frameCount, 3)
        return info.sessionID
    }

    /// Paint one frame's reference; returns the path of the mask written.
    @discardableResult
    private func paint(_ daemon: DaemonProcess, _ session: String,
                       frame: Int32 = 1) async throws -> String {
        var columns = Star_V1_HorizonColumns()
        columns.spaceWidth = 32
        columns.spaceHeight = 24
        columns.horizonY = [Int32](repeating: 12, count: 32)
        var request = Star_V1_SetReferenceHorizonRequest()
        request.sessionID = session
        request.frameIndex = frame
        request.columns = columns
        request.setStaticReference = true
        request.interaction.firstHorizonY = [Int32](repeating: 16, count: 32)
        request.interaction.bandTopY = [Int32](repeating: 6, count: 32)
        request.interaction.bandBottomY = [Int32](repeating: 20, count: 32)
        let response: Star_V1_SetReferenceHorizonResponse =
          try await daemon.call(method: "Horizon.SetReference", request: request)
        return response.referenceMask.path
    }

    /// `horizonAuto/reference.tiff` of the open sequence, beside the `horizonReference/` that
    /// holds `mask`: sky above `row`.
    private func plantAutomatic(beside mask: String, row: Int) throws {
        let temp = ((mask as NSString).deletingLastPathComponent as NSString)
          .deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: "\(temp)/horizonAuto",
                                                withIntermediateDirectories: true)
        let width = 32, height = 24
        var pixels = (0..<(width * height)).map { UInt8($0 / width < row ? 255 : 0) }
        let mat = pixels.withUnsafeMutableBytes {
            MatWrapper(width: width, height: height,
                       cvType: MatWrapper.cvType(forBitsPerComponent: 8, componentsPerPixel: 1),
                       bytesPerRow: width, data: $0.baseAddress!, takeOwnership: true)
        }
        XCTAssertTrue(mat.write(to: "\(temp)/horizonAuto/reference.tiff"))
    }

    private func progress(_ daemon: DaemonProcess,
                          _ uploadID: String) async throws -> [Star_V1_HorizonSubmissionProgressEvent]
    {
        var request = Star_V1_HorizonSubmissionProgressRequest()
        request.uploadID = uploadID
        let result = try await daemon.stream(method: "Horizon.SubmissionProgress", request: request)
        XCTAssertNil(result.failure)
        return try result.items.map { try Star_V1_HorizonSubmissionProgressEvent(serializedBytes: $0) }
    }

    private func assertError(_ code: Int32, file: StaticString = #filePath, line: UInt = #line,
                             _ body: () async throws -> Void) async
    {
        do {
            try await body()
            XCTFail("expected error \(code)", file: file, line: line)
        } catch DaemonProcess.DaemonDriverError.remoteError(let message, let got) {
            XCTAssertEqual(got, code, message, file: file, line: line)
        } catch {
            XCTFail("\(error)", file: file, line: line)
        }
    }
}

/// Just enough of the relay's protocol for one daemon: no limits, no faults but a held part.
private final class StubRelay: @unchecked Sendable {

    private struct Submission {
        let sizes: [Int]
        var parts: [String: Int] = [:]
    }

    private static let partSize = 500
    private let lock = NSLock()
    private var _requests: [String] = []
    private var _precisions: [String] = []
    private var _interactions: [[String]] = []
    private var _masks: [[String]] = []
    private var submissions: [String: Submission] = [:]
    private var created = 0
    private var gate: DispatchSemaphore?
    private var listener: Int32 = -1
    private let port: UInt16
    /// Signalled when the accept thread will not touch `listener` again.
    private let acceptDone = DispatchSemaphore(value: 0)
    let url: String

    static func id(_ n: Int) -> String { String(format: "%016x", n) }

    var requests: [String] { locked { _requests } }
    var precisions: [String] { locked { _precisions } }
    /// Per created submission, "frame method star_version" of each interaction record.
    var interactions: [[String]] { locked { _interactions } }
    /// Per created submission, "frame precision tags" of each mask.
    var masks: [[String]] { locked { _masks } }
    var bytesReceived: Int {
        locked { submissions.values.reduce(0) { $0 + $1.parts.values.reduce(0, +) } }
    }
    func holdParts() { locked { gate = DispatchSemaphore(value: 0) } }
    func releaseParts() {
        locked {
            gate?.signal()
            gate = nil
        }
    }

    init() throws {
        #if canImport(Darwin)
        let kind = SOCK_STREAM
        #else
        let kind = Int32(SOCK_STREAM.rawValue)
        #endif
        let fd = socket(AF_INET, kind, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && listen(fd, 16) == 0
                  && getsockname(fd, $0, &length) == 0
            }
        }
        guard fd >= 0, bound else { throw CocoaError(.featureUnsupported) }
        // the daemon must not hold the listening socket open
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        listener = fd
        port = UInt16(bigEndian: address.sin_port)
        url = "http://127.0.0.1:\(port)"
        let done = acceptDone
        Thread.detachNewThread { [weak self] in
            defer { done.signal() }
            while true {
                let connection = accept(fd, nil, nil)
                if connection < 0 { return }
                if self?.stopping ?? true { close(connection); return }
                Thread.detachNewThread { [weak self] in
                    self?.serve(connection)
                    close(connection)
                }
            }
        }
    }

    private var stopping: Bool { locked { listener < 0 } }

    /// The descriptor is closed only once the accept thread has left it: the next socket opened
    /// gets the same number, and a thread that started late would accept on that one.
    func stop() {
        releaseParts()
        let fd = locked { () -> Int32 in
            defer { listener = -1 }
            return listener
        }
        guard fd >= 0 else { return }
        wake()
        acceptDone.wait()
        close(fd)
    }

    /// A connection of its own, to bring `accept` back.
    private func wake() {
        #if canImport(Darwin)
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #else
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = port.bigEndian
        _ = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        close(fd)
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func serve(_ connection: Int32) {
        #if canImport(Darwin)
        var on: Int32 = 1
        setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let flags: Int32 = 0
        #else
        let flags = Int32(MSG_NOSIGNAL)
        #endif
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        func more() -> Bool {
            let n = recv(connection, &chunk, chunk.count, 0)
            if n <= 0 { return false }
            buffer.append(contentsOf: chunk[0..<n])
            return true
        }
        func send(_ text: String) {
            let bytes = Array(text.utf8)
            _ = bytes.withUnsafeBytes {
                #if canImport(Darwin)
                Darwin.send(connection, $0.baseAddress, $0.count, flags)
                #else
                Glibc.send(connection, $0.baseAddress, $0.count, flags)
                #endif
            }
        }
        var end: Range<Data.Index>?
        while end == nil {
            guard more() else { return }
            end = buffer.range(of: Data("\r\n\r\n".utf8))
        }
        guard let end else { return }
        let head = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self)
          .lowercased()
        let first = String(decoding: buffer.prefix { $0 != 13 }, as: UTF8.self)
          .components(separatedBy: " ")
        let length = head.components(separatedBy: "\r\n")
          .first { $0.hasPrefix("content-length:") }
          .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
        if head.contains("\r\nexpect:") { send("HTTP/1.1 100 Continue\r\n\r\n") }
        buffer = Data(buffer[end.upperBound...])
        while buffer.count < length {
            guard more() else { return }
        }
        guard first.count >= 2 else { return }
        let method = first[0], path = first[1]
        let wait = locked { () -> DispatchSemaphore? in
            _requests.append("\(method) \(path)")
            return method == "PUT" ? gate : nil
        }
        if let wait {
            _ = wait.wait(timeout: .now() + 60)
            return
        }
        let (status, answer) = locked { route(method, path, buffer) }
        let json = (try? JSONSerialization.data(withJSONObject: answer)) ?? Data()
        send("HTTP/1.1 \(status) X\r\nContent-Type: application/json\r\n"
               + "Content-Length: \(json.count)\r\nConnection: close\r\n\r\n"
               + String(decoding: json, as: UTF8.self))
    }

    private func route(_ method: String, _ path: String, _ body: Data) -> (Int, [String: Any]) {
        let parts = path.split(separator: "/").map(String.init)
        if method == "POST", parts.count == 2 {
            guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let submission = json["submission"] as? [String: Any],
                  let files = json["files"] as? [[String: Any]]
            else { return (400, ["error": "bad_json"]) }
            created += 1
            let id = Self.id(created)
            _precisions.append(submission["precision"] as? String ?? "")
            let records = submission["interaction"] as? [[String: Any]] ?? []
            _interactions.append(records.map { record -> String in
                let keys = ["frame", "method", "star_version"]
                return keys.map { record[$0] as? String ?? "?" }.joined(separator: " ")
            })
            let masks = submission["masks"] as? [[String: Any]] ?? []
            _masks.append(masks.map { mask -> String in
                let tags = (mask["tags"] as? [String])?.joined(separator: ",")
                return [mask["applies_to"] as? String, mask["precision"] as? String, tags]
                  .map { $0 ?? "-" }.joined(separator: " ")
            })
            submissions[id] = Submission(sizes: files.compactMap { $0["size"] as? Int })
            return (201, ["id": id, "part_size": Self.partSize])
        }
        guard parts.count >= 3, let submission = submissions[parts[2]] else {
            return (404, ["error": "not_found"])
        }
        let id = parts[2]
        switch (method, parts.count) {
        case ("DELETE", 3):
            return (200, ["id": id, "state": "aborted"])
        case ("GET", 4):
            let files = submission.sizes.enumerated().map { index, size -> [String: Any] in
                let count = (size + Self.partSize - 1) / Self.partSize
                return ["index": index, "size": size,
                        "received": (0..<count).filter { submission.parts["\(index)/\($0)"] != nil }]
            }
            return (200, ["id": id, "state": "open", "part_size": Self.partSize, "files": files])
        case ("POST", 4):
            return (200, ["id": id, "issue": 1, "url": "https://example.invalid/issues/1"])
        case ("PUT", 7):
            submissions[id]?.parts["\(parts[4])/\(parts[6])"] = body.count
            return (200, [:])
        default:
            return (404, ["error": "not_found"])
        }
    }
}

#endif
