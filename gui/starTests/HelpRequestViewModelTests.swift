import XCTest
import StarCore
@testable import Star

/// A2, A3 of the in-app help: what Send is enabled on, what it carries, and what each outcome shows.  No UI: a stand-in sender.
@MainActor
final class HelpRequestViewModelTests: XCTestCase {

    final class FakeSender: HelpSending, @unchecked Sendable {
        var result: Result<HelpRequestResult, HelpRequestError>
        private(set) var sent: [HelpRequest] = []
        private(set) var sentLogs: [[PreparedHelpLog]] = []
        init(_ result: Result<HelpRequestResult, HelpRequestError> = .success(HelpRequestResult(number: 42, url: "https://github.com/x/y/issues/42"))) {
            self.result = result
        }
        func send(_ help: HelpRequest, logs: [PreparedHelpLog],
                  onProgress: (@Sendable (Int, Int) -> Void)?) async throws -> HelpRequestResult {
            sent.append(help)
            sentLogs.append(logs)
            onProgress?(logs.count, logs.count)
            return try result.get()
        }
    }

    private let report = SystemReport(entries: [.init(key: "star.version", value: "1.2"), .init(key: "os.name", value: "macOS")])

    private let candidates = [
        HelpLogCandidate(name: "star-2026-12-08-10-00-00.txt", size: 9_000_000,
                         url: URL(fileURLWithPath: "/tmp/logs/star-2026-12-08-10-00-00.txt"), modified: Date()),
        HelpLogCandidate(name: "stard-2026-12-08-10-00-00.txt", size: 1_200,
                         url: URL(fileURLWithPath: "/tmp/logs/stard-2026-12-08-10-00-00.txt"), modified: Date()),
    ]

    private func model(_ sender: FakeSender, logs: [HelpLogCandidate] = []) -> HelpRequestViewModel {
        HelpRequestViewModel(sender: sender, report: report, logCandidates: logs,
                             prepareLogs: { $0.map { PreparedHelpLog(name: HelpLogAttachment.uploadName($0.name), data: Data([1])) } })
    }

    // A1: off by default; with it off nothing is sent, even with candidates.
    func testLogsAreOffByDefaultAndNothingIsSentWithoutThem() async {
        let sender = FakeSender()
        let m = model(sender, logs: candidates)
        XCTAssertFalse(m.attachLogs)
        XCTAssertTrue(m.logsToSend.isEmpty)
        m.setSummary("s")
        await m.send()
        XCTAssertEqual(sender.sentLogs, [[]])
        XCTAssertTrue(sender.sent[0].logs.isEmpty)
        XCTAssertEqual(m.sentMessage, localized("help.sent", 42))
    }

    // A2: with it on, exactly the candidates are sent.
    func testLogsOnSendsExactlyTheCandidates() async {
        let sender = FakeSender()
        let m = model(sender, logs: candidates)
        m.attachLogs = true
        XCTAssertEqual(m.logsToSend, candidates)
        m.setSummary("s")
        await m.send()
        XCTAssertEqual(sender.sentLogs[0].map(\.name), candidates.map { HelpLogAttachment.uploadName($0.name) })
        XCTAssertEqual(m.sentMessage, localized("help.logs.sent", 42))
        XCTAssertTrue(m.failedLogs.isEmpty)
    }

    // A3: no candidates disables the toggle and sends nothing even if it was set.
    func testNoCandidatesDisablesTheToggle() async {
        let sender = FakeSender()
        let m = model(sender)
        XCTAssertFalse(m.canAttachLogs)
        m.attachLogs = true
        XCTAssertTrue(m.logsToSend.isEmpty)
        m.setSummary("s")
        await m.send()
        XCTAssertEqual(sender.sentLogs, [[]])
    }

    // A3: a partial upload shows the issue link and the missing files.
    func testPartialUploadNamesTheMissingLogs() async {
        let missing = HelpLogAttachment.uploadName(candidates[1].name)
        let sender = FakeSender(.success(HelpRequestResult(number: 7, url: "https://github.com/x/y/issues/7", failedLogs: [missing])))
        let m = model(sender, logs: candidates)
        m.attachLogs = true
        m.setSummary("s")
        await m.send()
        XCTAssertEqual(m.phase, .sent(number: 7, url: "https://github.com/x/y/issues/7"))
        XCTAssertEqual(m.failedLogs, [missing])
        XCTAssertEqual(m.sentMessage, localized("help.logs.partial", 7, missing))
        XCTAssertTrue(m.sentMessage?.contains(missing) == true)
    }

    func testSendIsDisabledUntilThereIsASummary() {
        let m = model(FakeSender())
        XCTAssertFalse(m.canSend)
        m.setSummary("   ")
        XCTAssertFalse(m.canSend)
        m.setSummary("It crashes")
        XCTAssertTrue(m.canSend)
    }

    func testTheLimitsAreEnforced() {
        let m = model(FakeSender())
        m.setSummary(String(repeating: "a", count: 300))
        XCTAssertEqual(m.summary.count, 120)
        m.setDescription(String(repeating: "b", count: 25_000))
        XCTAssertEqual(m.description.count, 20_000)
    }

    func testWithTheToggleOffNoSystemDetailsAreSent() async {
        let sender = FakeSender()
        let m = model(sender)
        m.setSummary("s"); m.includeSystem = false
        await m.send()
        XCTAssertEqual(sender.sent.count, 1)
        XCTAssertNil(sender.sent[0].system)
        XCTAssertEqual(sender.sent[0].client, "gui")
    }

    func testWithTheToggleOnTheEntriesSentAreThePreview() async {
        let sender = FakeSender()
        let m = model(sender)
        m.setSummary("s"); m.setDescription("d")
        await m.send()
        let system = try? XCTUnwrap(sender.sent.first?.system)
        let lines = Set((system ?? [:]).map { "\($0.key): \($0.value)" })
        XCTAssertEqual(lines, Set(m.previewText.split(separator: "\n").map(String.init)))
        XCTAssertEqual(sender.sent[0].description, "d")
    }

    func testSuccessShowsTheIssueNumberAndLink() async {
        let m = model(FakeSender())
        m.setSummary("s")
        await m.send()
        XCTAssertEqual(m.phase, .sent(number: 42, url: "https://github.com/x/y/issues/42"))
        XCTAssertNil(m.errorKey)
    }

    func testEachErrorShowsItsMessageAndKeepsTheText() async {
        let cases: [(HelpRequestError, String)] = [
            (.rateLimited, "help.error.rate_limited"), (.disabled, "help.error.disabled"),
            (.rejected("bad"), "help.error.rejected"), (.server, "help.error.server"), (.network("x"), "help.error.network"),
        ]
        for (error, key) in cases {
            let m = model(FakeSender(.failure(error)))
            m.setSummary("keep me"); m.setDescription("and me")
            await m.send()
            XCTAssertEqual(m.errorKey, key)
            XCTAssertEqual(m.phase, .editing)
            XCTAssertEqual(m.summary, "keep me")
            XCTAssertEqual(m.description, "and me")
            XCTAssertTrue(m.canSend, "the user can retry")
        }
    }
}
