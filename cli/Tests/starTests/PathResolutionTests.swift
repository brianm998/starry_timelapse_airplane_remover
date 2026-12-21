import ArgumentParser
import XCTest
@testable import star

/// Every path the cli is given becomes absolute at the top of `run()`.
final class PathResolutionTests: XCTestCase {

    func testURLInputIsNotResolved() throws {
        let link = "https://example.com/x.mp4"
        var cli = try StarCli.parse([link, "--download-to", "downloads"])
        cli.resolvePaths(relativeTo: "/work")
        XCTAssertEqual(cli.imageSequenceDirname, link)
        XCTAssertEqual(cli.downloadTo, "/work/downloads")
    }


    func testEveryPathBecomesAbsolute() throws {
        var cli = try StarCli.parse(["-o", "out/", "--render-video", "--video-path", "../v.mov", "seq", "final"])
        cli.resolvePaths(relativeTo: "/work/a")
        XCTAssertEqual(cli.outputPath, "/work/a/out")
        XCTAssertEqual(cli.videoPath, "/work/v.mov")
        XCTAssertEqual(cli.imageSequenceDirname, "/work/a/seq")
        XCTAssertEqual(cli.finalOutputDirname, "/work/a/final")
    }

    func testOddNamesAreMadeSafe() throws {
        XCTAssertEqual(StarCli.absolutePath("-night.mov", relativeTo: "/cwd"), "/cwd/-night.mov")
        XCTAssertEqual(StarCli.absolutePath("a:b.mov", relativeTo: "/cwd"), "/cwd/a:b.mov")
        XCTAssertEqual(StarCli.absolutePath("~/x.mov", relativeTo: "/cwd"),
                       NSHomeDirectory() + "/x.mov")
        XCTAssertEqual(StarCli.absolutePath("/Volumes/v/./a/../b/", relativeTo: "/cwd"), "/Volumes/v/b")
        var cli = try StarCli.parse(["--", "-night.mov"])
        XCTAssertEqual(cli.imageSequenceDirname, "-night.mov")
        cli.resolvePaths(relativeTo: "/cwd")
        XCTAssertEqual(cli.imageSequenceDirname, "/cwd/-night.mov")
    }

    func testRunResolvesPathsFirst() throws {
        let source = try starCliSource()
        let runStart = try offset(of: "mutating func run() async throws {", in: source)
        let call = try offset(of: "        resolvePaths()\n", in: source)
        let between = source.dropFirst(runStart + "mutating func run() async throws {".count).prefix(call - runStart - "mutating func run() async throws {".count)
        XCTAssertTrue(between.allSatisfy { $0.isWhitespace }, "resolvePaths() must be the first statement of run()")
        XCTAssertFalse(source.contains("currentDirectoryPath + \"/\" +"))
    }
}
