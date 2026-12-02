import XCTest

/// Locating, reading and searching the cli's own sources, for the tests that pin how `StarCli.run()` is wired
/// (`run()` needs a real image sequence on disk, so the wiring is checked as the syntactic property it is).
extension XCTestCase {
    /// cli/Tests/starTests/CliSources.swift -> cli/Sources/star/<filename>
    func cliSource(named filename: String) throws -> String {
        let cliDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let file = cliDir.appendingPathComponent("Sources/star").appendingPathComponent(filename)
        return try String(contentsOf: file, encoding: .utf8)
    }

    func starCliSource() throws -> String {
        let source = try cliSource(named: "StarCli.swift")
        XCTAssertTrue(source.contains("struct StarCli"), "did not find StarCli.swift itself")
        return source
    }

    func offsets(of needle: String, in source: String) -> [Int] {
        var found: [Int] = []
        var searchFrom = source.startIndex
        while let range = source.range(of: needle, range: searchFrom..<source.endIndex) {
            found.append(source.distance(from: source.startIndex, to: range.lowerBound))
            searchFrom = range.upperBound
        }
        return found
    }

    /// The offset of the one occurrence of `needle` in StarCli.swift.
    func offset(of needle: String, in source: String) throws -> Int {
        let found = offsets(of: needle, in: source)
        XCTAssertEqual(found.count, 1, "expected exactly one '\(needle)' in StarCli.swift")
        return try XCTUnwrap(found.first)
    }
}
