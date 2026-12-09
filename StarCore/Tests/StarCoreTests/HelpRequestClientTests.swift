import XCTest
@testable import StarCore

#if canImport(Darwin) || canImport(Glibc)

final class HelpRequestClientTests: XCTestCase {

    private var relay: HorizonStubRelay!

    override func setUpWithError() throws { relay = try HorizonStubRelay() }
    override func tearDown() { relay?.stop() }

    private func client() -> HelpRequestClient { HelpRequestClient(baseURL: relay.url) }

    func testSendPostsTheDocumentedJSON() async throws {
        let help = HelpRequest(summary: "It crashes", description: "At frame 3",
                               system: ["os.name": "macOS"], client: "gui")
        let result = try await client().send(help)
        XCTAssertEqual(result.number, 101)
        XCTAssertTrue(result.url.hasSuffix("/101"))
        XCTAssertEqual(relay.requests, ["POST /v1/help"])
        let body = try XCTUnwrap(relay.helps.first)
        XCTAssertEqual(body["protocol"] as? Int, 1)
        XCTAssertEqual(body["summary"] as? String, "It crashes")
        XCTAssertEqual(body["description"] as? String, "At frame 3")
        XCTAssertEqual(body["client"] as? String, "gui")
        XCTAssertEqual(body["system"] as? [String: String], ["os.name": "macOS"])
    }

    func testNoSystemSendsNull() async throws {
        _ = try await client().send(HelpRequest(summary: "s", description: "d", system: nil,
                                                client: "cli"))
        let body = try XCTUnwrap(relay.helps.first)
        XCTAssertTrue(body["system"] is NSNull, "\(String(describing: body["system"]))")
        XCTAssertNotNil(body.index(forKey: "system"))
    }

    func testErrorsMap() async {
        let help = HelpRequest(summary: "s", description: "d", system: nil, client: "gui")
        let cases: [(Int, String, HelpRequestError)] = [
            (429, "rate_limited", .rateLimited),
            (503, "help_disabled", .disabled),
            (400, "bad_json", .rejected("bad_json")),
            (413, "too_large", .rejected("too_large")),
            (502, "github", .server),
        ]
        for (status, code, expected) in cases {
            relay.inject(.status(status, code), "POST", "/v1/help")
            do {
                _ = try await client().send(help)
                XCTFail("\(status) should throw")
            } catch {
                XCTAssertEqual(error as? HelpRequestError, expected, "\(status)")
            }
        }
        XCTAssertEqual(relay.helps.count, 0)
    }

    private func logs() -> [PreparedHelpLog] {
        [PreparedHelpLog(name: "Star-logs-a.txt.gz", data: Data(repeating: 1, count: 30)),
         PreparedHelpLog(name: "stard-b.txt.gz", data: Data(repeating: 2, count: 50))]
    }

    private let help = HelpRequest(summary: "s", description: "d", system: nil, client: "gui")

    func testLogsAreDeclaredThenUploaded() async throws {
        let progress = ProgressLog()
        let result = try await client().send(help, logs: logs()) { done, total in progress.add(done, total) }
        XCTAssertEqual(result.failedLogs, [])
        let declared = try XCTUnwrap(relay.helps.first?["logs"] as? [[String: Any]])
        XCTAssertEqual(declared.map { $0["name"] as? String }, ["Star-logs-a.txt.gz", "stard-b.txt.gz"])
        XCTAssertEqual(declared.map { $0["size"] as? Int }, [30, 50])
        XCTAssertEqual(relay.helpLogs, logs().map(\.data))
        XCTAssertEqual(relay.requests.count, 3)
        XCTAssertEqual(progress.values.last?.0, 2)
        XCTAssertEqual(progress.values.last?.1, 2)
    }

    func testNoLogsLeavesTheKeyOut() async throws {
        _ = try await client().send(help, logs: [])
        XCTAssertNil(relay.helps.first?["logs"])
    }

    /// A6: a log that fails to upload does not undo the issue, and is named.
    func testFailedLogUploadStillReturnsTheIssue() async throws {
        relay.inject(.status(502, "github"), "PUT", "/v1/help/.*/logs/1")
        let result = try await client().send(help, logs: logs())
        XCTAssertEqual(result.number, 101)
        XCTAssertEqual(result.failedLogs, ["stard-b.txt.gz"])
        XCTAssertEqual(relay.helpLogs, [logs()[0].data])
    }

    func testEveryLogFailingIsReported() async throws {
        relay.inject(.status(502, "github"), "PUT", "/v1/help/.*/logs/.*", times: 2)
        let result = try await client().send(help, logs: logs())
        XCTAssertEqual(result.number, 101)
        XCTAssertEqual(result.failedLogs, logs().map(\.name))
    }

    func testNoNetwork() async {
        relay.stop()
        let help = HelpRequest(summary: "s", description: "d", system: nil, client: "gui")
        do {
            _ = try await client().send(help)
            XCTFail("should throw")
        } catch let HelpRequestError.network(message) {
            XCTAssertFalse(message.isEmpty)
        } catch {
            XCTFail("\(error)")
        }
    }

    func testMessageKeysAndCodes() {
        XCTAssertEqual(HelpRequestError.rejected("x").code, "rejected:x")
        XCTAssertEqual(HelpRequestError.rateLimited.code, "rate_limited")
        XCTAssertEqual(Set([HelpRequestError.rateLimited, .disabled, .rejected("a"), .server,
                            .network("n")].map(\.messageKey)).count, 5)
    }
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [(Int, Int)] = []
    func add(_ done: Int, _ total: Int) { lock.lock(); _values.append((done, total)); lock.unlock() }
    var values: [(Int, Int)] { lock.lock(); defer { lock.unlock() }; return _values }
}

#endif
