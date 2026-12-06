import XCTest
@testable import StarCore

final class SystemReportTests: XCTestCase {

    static let keys = [
        "star.version", "star.client", "star.build", "os.name", "os.version", "os.arch",
        "os.translated", "cpu.model", "cpu.cores.physical", "cpu.cores.logical", "hw.model",
        "memory.total", "disk.scratch_free", "gpu.name", "gpu.available",
        "gpu.full_acceleration", "gpu.merge_forced_off", "ui.language", "locale",
    ]

    func testMacReportHasEveryKey() throws {
        #if os(macOS)
        let report = SystemReport.current(client: "gui")
        let values = report.dictionary
        for key in Self.keys {
            XCTAssertFalse((values[key] ?? "").isEmpty, key)
        }
        XCTAssertEqual(values["star.version"], Config.latestVersion)
        XCTAssertEqual(values["star.client"], "gui")
        XCTAssertEqual(values["os.name"], "macOS")
        XCTAssertEqual(report.entries.map(\.key), Self.keys)
        #else
        throw XCTSkip("macOS only")
        #endif
    }

    func testNoPersonalPaths() {
        let home = NSHomeDirectory()
        let user = NSUserName()
        let report = SystemReport.current(client: "cli", extra: [
            "jvm.home": "\(home)/jdk",
            "jvm.path": "/usr/lib/jvm/java",
            "jvm.win": "C:\\Users\\someone",
            "jvm.owner": "run by \(user) here",
            "jvm.fine": "OpenJDK 21",
        ])
        let values = report.dictionary
        XCTAssertEqual(values["jvm.fine"], "OpenJDK 21")
        XCTAssertNil(values["jvm.path"])
        XCTAssertNil(values["jvm.win"])
        XCTAssertEqual(values["jvm.home"], nil, "\(values["jvm.home"] ?? "")")
        for entry in report.entries {
            if home.count > 1 { XCTAssertFalse(entry.value.contains(home), entry.key) }
            XCTAssertFalse(entry.value.hasPrefix("/"), entry.key)
            XCTAssertFalse(entry.value.hasPrefix("~/"), entry.key)
        }
        if user.count > 1 {
            XCTAssertFalse(report.entries.contains { $0.value.contains(user) })
            XCTAssertEqual(values["jvm.owner"]?.contains("<user>"), true)
        }
    }

    func testRelayLimits() {
        var extra: [String: String] = [
            "Bad Key": "x", "UPPER": "x", "": "x", "aa.ok_1": "fine",
            String(repeating: "a", count: 49): "x",
            "b.long_value": String(repeating: "v", count: 900),
        ]
        for i in 0..<100 { extra["extra.k\(i)"] = "v" }
        let report = SystemReport.current(client: "desktop", extra: extra)
        XCTAssertLessThanOrEqual(report.entries.count, 64)
        var seen = Set<String>()
        for entry in report.entries {
            XCTAssertTrue(SystemReport.isValidKey(entry.key), entry.key)
            XCTAssertFalse(entry.value.isEmpty, entry.key)
            XCTAssertLessThanOrEqual(entry.value.count, 500, entry.key)
            XCTAssertTrue(seen.insert(entry.key).inserted, entry.key)
        }
        let values = report.dictionary
        XCTAssertNil(values["Bad Key"])
        XCTAssertNil(values["UPPER"])
        XCTAssertEqual(values["aa.ok_1"], "fine")
        // the built-in entries come first and survive the cap
        XCTAssertEqual(values["star.client"], "desktop")
        XCTAssertEqual(values["star.version"], Config.latestVersion)
    }
}
