import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Foundation
import StarCore
import StarDaemonMessages
import SwiftProtobuf
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

#if canImport(Darwin) || canImport(Glibc)

/// `Help.GetSystemReport` and `Help.Submit` through a spawned `stard` against a stub relay.
final class HelpRPCTests: XCTestCase {

    private var scratch: String!
    private var relay: HelpStub!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
          .appendingPathComponent("stard-help-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        relay = try HelpStub()
    }

    override func tearDownWithError() throws {
        relay?.stop()
        if let scratch { try? FileManager.default.removeItem(atPath: scratch) }
    }

    private func launch() throws -> DaemonProcess {
        let binary = DaemonIntegrationTests.stardPath
        XCTAssertTrue(FileManager.default.fileExists(atPath: binary), binary)
        var environment = ProcessInfo.processInfo.environment
        environment["STAR_HORIZON_RELAY_URL"] = relay.url
        environment["STAR_RUN_MARKER_DIR"] = "\(scratch!)/runs"
        environment["STAR_USE_GPU_FOR_MERGE"] = "0"
        return try DaemonProcess(binaryPath: binary, scratchDir: scratch, environment: environment)
    }

    func testAStoppedHelpStubLeavesTheNextOneAlone() async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var stopped: [HelpStub] = []
        for round in 0..<300 {
            let old = try HelpStub()
            old.stop()
            stopped.append(old)
            let next = try HelpStub()
            defer { next.stop() }
            for _ in 0..<4 {
                var request = URLRequest(url: try XCTUnwrap(URL(string: next.url + "/v1/help/a/logs/0")), timeoutInterval: 10)
                request.httpMethod = "PUT"
                _ = try? await session.data(for: request)
            }
            XCTAssertEqual(next.puts.count, 4, "round \(round)")
            if next.puts.count != 4 { break }
        }
    }

    func testSystemReportAndSubmit() async throws {
        let daemon = try launch()
        defer { daemon.terminate() }

        var reportRequest = Star_V1_GetSystemReportRequest()
        reportRequest.client = "desktop"
        reportRequest.extra = ["jvm.version": "21.0.1", "Bad Key": "x"]
        let report: Star_V1_GetSystemReportResponse =
          try await daemon.call(method: "Help.GetSystemReport", request: reportRequest)
        let values = Dictionary(report.entries.map { ($0.key, $0.value) },
                                uniquingKeysWith: { _, last in last })
        XCTAssertEqual(values["star.client"], "desktop")
        XCTAssertEqual(values["star.version"], Config.latestVersion)
        XCTAssertEqual(values["jvm.version"], "21.0.1")
        XCTAssertNil(values["Bad Key"])

        // Submit sends exactly what GetSystemReport returned for the same inputs
        var submit = Star_V1_SubmitHelpRequest()
        submit.summary = "It crashes"
        submit.description_p = "At frame 3"
        submit.includeSystem = true
        submit.client = "desktop"
        submit.extra = reportRequest.extra
        let sent: Star_V1_SubmitHelpResponse =
          try await daemon.call(method: "Help.Submit", request: submit)
        XCTAssertEqual(sent.errorCode, "")
        XCTAssertEqual(sent.issueNumber, 77)
        XCTAssertTrue(sent.issueURL.hasSuffix("/77"))
        var body = try XCTUnwrap(relay.bodies.first)
        XCTAssertEqual(body["summary"] as? String, "It crashes")
        XCTAssertEqual(body["description"] as? String, "At frame 3")
        XCTAssertEqual(body["client"] as? String, "desktop")
        // free disk space may move between the two calls
        var expected = values
        var system = try XCTUnwrap(body["system"] as? [String: String])
        expected["disk.scratch_free"] = nil
        system["disk.scratch_free"] = nil
        XCTAssertEqual(system, expected)

        // without system details: null
        submit.includeSystem = false
        let bare: Star_V1_SubmitHelpResponse =
          try await daemon.call(method: "Help.Submit", request: submit)
        XCTAssertEqual(bare.errorCode, "")
        body = try XCTUnwrap(relay.bodies.last)
        XCTAssertTrue(body["system"] is NSNull)
    }

    /// A7: `Help.ListLogs` names what `Help.Submit` with `attach_logs` uploads.
    func testListLogsAndSubmitWithLogs() async throws {
        let daemon = try launch()
        defer { daemon.terminate() }

        let listed: Star_V1_ListHelpLogsResponse =
          try await daemon.call(method: "Help.ListLogs", request: Star_V1_ListHelpLogsRequest())
        XCTAssertLessThanOrEqual(listed.logs.count, 4)
        XCTAssertEqual(listed.folder, DiagnosticLog.directory().path)  // ~/Library/Logs/star, or .../star/logs on Linux
        for log in listed.logs {
            XCTAssertTrue(log.name.hasSuffix(".txt"), log.name)
            XCTAssertGreaterThan(log.size, 0)
        }

        var submit = Star_V1_SubmitHelpRequest()
        submit.summary = "With logs"
        submit.description_p = "d"
        submit.client = "desktop"
        submit.attachLogs = true
        let sent: Star_V1_SubmitHelpResponse =
          try await daemon.call(method: "Help.Submit", request: submit)
        XCTAssertEqual(sent.errorCode, "")
        XCTAssertEqual(sent.issueNumber, 77)
        XCTAssertEqual(sent.failedLogs, [])
        let body = try XCTUnwrap(relay.bodies.last)
        let declared = (body["logs"] as? [[String: Any]]) ?? []
        // the daemon's own log is written in the same directory, so a list taken first is a subset
        XCTAssertGreaterThanOrEqual(declared.count, min(listed.logs.count, 1))
        XCTAssertLessThanOrEqual(declared.count, 4)
        for entry in declared {
            let name = try XCTUnwrap(entry["name"] as? String)
            XCTAssertNotNil(name.range(of: #"^[A-Za-z0-9._-]{1,80}\.txt\.gz$"#, options: .regularExpression), name)
        }
        XCTAssertEqual(relay.puts.count, declared.count)
        for (put, entry) in zip(relay.puts, declared) {
            XCTAssertEqual(Array(put.prefix(2)), [0x1f, 0x8b])
            XCTAssertEqual(put.count, entry["size"] as? Int)
        }

        // without attach_logs nothing is declared
        submit.attachLogs = false
        _ = try await daemon.call(method: "Help.Submit", request: submit) as Star_V1_SubmitHelpResponse
        XCTAssertNil(relay.bodies.last?["logs"])
    }

    func testRelayErrorsComeBackInErrorCode() async throws {
        let daemon = try launch()
        defer { daemon.terminate() }
        var submit = Star_V1_SubmitHelpRequest()
        submit.summary = "s"
        submit.description_p = "d"
        submit.client = "gui"
        let cases: [(Int, String, String)] = [
            (429, "rate_limited", "rate_limited"), (503, "help_disabled", "disabled"),
            (400, "bad_json", "rejected:bad_json"), (502, "github", "server"),
        ]
        for (status, code, expected) in cases {
            relay.fail(status, code)
            let answer: Star_V1_SubmitHelpResponse =
              try await daemon.call(method: "Help.Submit", request: submit)
            XCTAssertEqual(answer.errorCode, expected, "\(status)")
            XCTAssertEqual(answer.issueNumber, 0)
        }
        // no network
        relay.stop()
        let gone: Star_V1_SubmitHelpResponse =
          try await daemon.call(method: "Help.Submit", request: submit)
        XCTAssertEqual(gone.errorCode, "network")
    }
}

/// `POST /v1/help` only: answers 200 `{number: 77, url}` unless told to fail.
private final class HelpStub: @unchecked Sendable {
    private let lock = NSLock()
    private var _bodies: [[String: Any]] = []
    private var failure: (Int, String)?
    private var _puts: [Data] = []
    private var listener: Int32 = -1
    private let port: UInt16
    /// Signalled when the accept thread will not touch `listener` again.
    private let acceptDone = DispatchSemaphore(value: 0)
    let url: String

    var bodies: [[String: Any]] { locked { _bodies } }
    /// The body of every log upload.
    var puts: [Data] { locked { _puts } }
    func fail(_ status: Int, _ code: String) { locked { failure = (status, code) } }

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
        #endif
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        func more() -> Bool {
            let n = recv(connection, &chunk, chunk.count, 0)
            if n <= 0 { return false }
            buffer.append(contentsOf: chunk[0..<n])
            return true
        }
        var end: Range<Data.Index>?
        while end == nil {
            guard more() else { return }
            end = buffer.range(of: Data("\r\n\r\n".utf8))
        }
        guard let end else { return }
        let head = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self)
          .lowercased()
        let length = head.components(separatedBy: "\r\n")
          .first { $0.hasPrefix("content-length:") }
          .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
        buffer = Data(buffer[end.upperBound...])
        while buffer.count < length {
            guard more() else { return }
        }
        let requestLine = head.components(separatedBy: "\r\n").first ?? ""
        let (status, answer): (Int, [String: Any]) = locked {
            if requestLine.hasPrefix("put /v1/help/") {
                _puts.append(buffer)
                return (200, ["index": 0])
            }
            if let (status, code) = failure { return (status, ["error": code]) }
            var answer: [String: Any] = ["number": 77, "url": "https://example.invalid/issues/77"]
            if let json = try? JSONSerialization.jsonObject(with: buffer) as? [String: Any] {
                _bodies.append(json)
                if let logs = json["logs"] as? [[String: Any]], !logs.isEmpty {
                    answer["upload"] = ["id": "0123456789abcdef", "token": "tok"] // mason:allow-secret
                }
            }
            return (200, answer)
        }
        let json = (try? JSONSerialization.data(withJSONObject: answer)) ?? Data()
        let text = "HTTP/1.1 \(status) X\r\nContent-Type: application/json\r\n"
          + "Content-Length: \(json.count)\r\nConnection: close\r\n\r\n"
          + String(decoding: json, as: UTF8.self)
        let bytes = Array(text.utf8)
        #if canImport(Darwin)
        _ = bytes.withUnsafeBytes { Darwin.send(connection, $0.baseAddress, $0.count, 0) }
        #else
        _ = bytes.withUnsafeBytes { Glibc.send(connection, $0.baseAddress, $0.count, Int32(MSG_NOSIGNAL)) }
        #endif
    }
}

#endif
