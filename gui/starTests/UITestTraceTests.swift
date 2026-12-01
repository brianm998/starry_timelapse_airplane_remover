import Foundation
import XCTest
@testable import Star

/// The trace a UI test reads (decision 1484): silent without the probes, one appended line per note with them.
@MainActor
final class UITestTraceTests: XCTestCase {
    private var directory = URL(fileURLWithPath: "/")

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ui-trace-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var trace: URL { directory.appendingPathComponent(UITestTrace.fileName) }

    func testDisabledWritesNothingAndBuildsNoMessage() {
        var built = false
        func message() -> String { built = true; return "tap" }
        UITestTrace.note(message(), enabled: false, directory: directory.path)
        XCTAssertFalse(built)
        XCTAssertFalse(FileManager.default.fileExists(atPath: trace.path))
    }

    /// The test host is launched without `-StarUITestProbes`, so the default is off.
    func testWithoutTheProbesTheDefaultIsOff() {
        UITestTrace.note("tap", directory: directory.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: trace.path))
    }

    func testEnabledAppendsOneLinePerNoteInOrder() throws {
        UITestTrace.note("first", enabled: true, directory: directory.path)
        UITestTrace.note("second\nhalf", enabled: true, directory: directory.path)
        UITestTrace.note("third", enabled: true, directory: directory.path)
        XCTAssertEqual(try String(contentsOf: trace, encoding: .utf8), "first\nsecond half\nthird\n")
    }

    func testAPointIsWrittenInWholeNumbers() {
        XCTAssertEqual(UITestTrace.point(CGPoint(x: 471.7735, y: 225.2)), "(472,225)")
    }

    func testADirectoryThatIsNotThereIsIgnored() {
        let missing = directory.appendingPathComponent("missing")
        UITestTrace.note("tap", enabled: true, directory: missing.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }
}
