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

#endif
