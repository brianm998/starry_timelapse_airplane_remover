import XCTest
@testable import StarCore

final class HelpLogAttachmentTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
          .appendingPathComponent("help-logs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() { if let directory { try? FileManager.default.removeItem(at: directory) } }

    private let identity = HelpLogAttachment.Identity(home: "/Users/jane.doe", user: "jdoe99",
                                                      host: "Janes-MacBook.local")

    @discardableResult
    private func write(_ name: String, _ text: String = "line\n", age: TimeInterval) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)],
                                              ofItemAtPath: url.path)
        return url
    }

    // MARK: - A5

    func testCandidatesAreTheNewestOfEachKindAndOneBefore() throws {
        try write("Star-logs-2026-12-01-10-00-00.txt", age: 500)
        try write("Star-logs-2026-12-02-10-00-00.txt", age: 400)
        try write("Star-logs-2026-12-03-10-00-00.txt", age: 300)
        try write("stard-2026-12-01-10-00-00.txt", age: 450)
        try write("stard-2026-12-04-10-00-00.txt", age: 100)
        try write("stard-2026-12-03-09-00-00.txt", age: 200)
        let names = HelpLogAttachment.candidates(in: directory).map(\.name)
        XCTAssertEqual(names, ["stard-2026-12-04-10-00-00.txt", "stard-2026-12-03-09-00-00.txt",
                               "Star-logs-2026-12-03-10-00-00.txt", "Star-logs-2026-12-02-10-00-00.txt"])
    }

    func testCandidatesIgnoreOtherFilesAndReportSizes() throws {
        try write("stard-2026-12-04-10-00-00.txt", "abcde\n", age: 10)
        try write("notes.txt", age: 5)
        try write("stard-2026-12-04-10-00-00.txt.gz", age: 5)
        try write("secrets.pdf", age: 1)
        try write("stard-2026-12-05-10-00-00.txt", "", age: 1)   // empty: nothing to attach
        let found = HelpLogAttachment.candidates(in: directory)
        XCTAssertEqual(found.map(\.name), ["stard-2026-12-04-10-00-00.txt"])
        XCTAssertEqual(found.first?.size, 6)
        XCTAssertEqual(found.first?.url.deletingLastPathComponent().standardizedFileURL,
                       directory.standardizedFileURL)
    }

    func testCandidatesAtMostFourAndNoneWithoutTheDirectory() throws {
        for kind in ["a", "b", "c"] {
            for day in 1...3 { try write("\(kind)-2026-12-0\(day)-10-00-00.txt", age: Double(day * 10)) }
        }
        XCTAssertEqual(HelpLogAttachment.candidates(in: directory).count, 4)
        XCTAssertEqual(HelpLogAttachment.candidates(in: directory.appendingPathComponent("none")), [])
    }

    func testUploadNamesSatisfyTheRelay() {
        XCTAssertEqual(HelpLogAttachment.uploadName("stard-2026-12-04-10-00-00.txt"),
                       "stard-2026-12-04-10-00-00.txt.gz")
        let odd = HelpLogAttachment.uploadName("Star logs é-2026-12-04-10-00-00-\(String(repeating: "x", count: 90)).txt")
        XCTAssertNotNil(odd.range(of: #"^[A-Za-z0-9._-]{1,80}\.txt\.gz$"#, options: .regularExpression), odd)
    }

    // MARK: - A4

    func testScrubTakesOutWhoAndWhere() {
        let text = """
        opened /Users/jane.doe/Pictures/night/a.tif as jdoe99 on Janes-MacBook.local
        host janes-macbook said hi; mail jane.doe+star@example.co.uk or JDoe99@Mail.com now
        """
        let out = HelpLogAttachment.scrub(text, identity: identity)
        for secret in ["/Users/jane.doe", "jdoe99", "Janes-MacBook", "janes-macbook", "example.co.uk",
                       "Mail.com", "jane.doe"] {
            XCTAssertFalse(out.lowercased().contains(secret.lowercased()), "\(secret) in \(out)")
        }
        XCTAssertTrue(out.contains("~/Pictures/night/a.tif"))
        XCTAssertTrue(out.contains("<host>"))
        XCTAssertEqual(out.components(separatedBy: "<email>").count, 3)
        XCTAssertTrue(out.contains("as <user> on"))
    }

    func testPrepareTextKeepsTheNewestWholeLinesAndSaysWhatWasDropped() {
        let lines = (0..<100).map { "line \($0) /Users/jane.doe/x" }
        let data = Data((lines.joined(separator: "\n") + "\n").utf8)
        let out = HelpLogAttachment.prepareText(data, identity: identity, maxTextBytes: 200)
        let kept = out.components(separatedBy: "\n")
        XCTAssertTrue(kept[0].hasPrefix("[star: the first "), kept[0])
        XCTAssertTrue(kept[0].hasSuffix("bytes of this log were dropped]"))
        XCTAssertEqual(kept[1].hasPrefix("line "), true)
        XCTAssertEqual(kept[kept.count - 2], "line 99 ~/x")
        XCTAssertFalse(out.contains("line 0 "))
        let dropped = Int(kept[0].dropFirst("[star: the first ".count).prefix { $0.isNumber }) ?? 0
        let keptBytes = data.count - dropped
        XCTAssertLessThanOrEqual(keptBytes, 200)
        XCTAssertGreaterThan(keptBytes, 0)
        // a short log is not touched
        let whole = HelpLogAttachment.prepareText(Data("a\nb\n".utf8), identity: identity, maxTextBytes: 200)
        XCTAssertEqual(whole, "a\nb\n")
    }

    func testPrepareGzipsTheScrubbedTextAndItGunzipsBack() throws {
        let body = (0..<2000).map { "12:00:\($0) opened /Users/jane.doe/a for jdoe99 (jane.doe@example.com)" }
          .joined(separator: "\n") + "\n"
        try write("stard-2026-12-04-10-00-00.txt", body, age: 10)
        let candidates = HelpLogAttachment.candidates(in: directory)
        let prepared = HelpLogAttachment.prepare(candidates, identity: identity)
        XCTAssertEqual(prepared.map(\.name), ["stard-2026-12-04-10-00-00.txt.gz"])
        let data = try XCTUnwrap(prepared.first?.data)
        XCTAssertEqual(Array(data.prefix(2)), [0x1f, 0x8b])
        XCTAssertLessThan(data.count, body.utf8.count / 4, "repetitive text should shrink")
        let expected = HelpLogAttachment.prepareText(Data(body.utf8), identity: identity)
        XCTAssertEqual(try gunzip(data), expected)
        XCTAssertFalse(expected.contains("jdoe99"))
    }

    func testGzipOfAwkwardInputs() throws {
        var random = SystemRandomNumberGenerator()
        let noise = Data((0..<5000).map { _ in UInt8.random(in: 0...255, using: &random) })
        let runs = Data(repeating: 0x41, count: 70_000)
        var mixedBytes = [UInt8]()
        for i in 0..<40_000 {
            let value: Int = (i / 7 + i % 13) & 0xFF
            mixedBytes.append(UInt8(value))
        }
        let mixed = Data(mixedBytes)
        for input in [Data(), Data("a".utf8), noise, runs, mixed] {
            let out = Gzip.compress(input)
            XCTAssertEqual(try gunzipData(out), input, "\(input.count) bytes")
        }
    }

    // MARK: - gunzip through the system tool (Linux and macOS ship one)

    private func gunzipData(_ data: Data) throws -> Data {
        #if os(Windows)
        throw XCTSkip("no gzip")
        #else
        let input = directory.appendingPathComponent("in-\(UUID().uuidString).gz")
        try data.write(to: input)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        if !FileManager.default.isExecutableFile(atPath: "/usr/bin/gzip") {
            process.executableURL = URL(fileURLWithPath: "/bin/gzip")
        }
        guard FileManager.default.isExecutableFile(atPath: process.executableURL!.path) else {
            throw XCTSkip("no gzip")
        }
        process.arguments = ["-dc", input.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "gzip -dc failed")
        return out
        #endif
    }

    private func gunzip(_ data: Data) throws -> String {
        String(decoding: try gunzipData(data), as: UTF8.self)
    }
}
