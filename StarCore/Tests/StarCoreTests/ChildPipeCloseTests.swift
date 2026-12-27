import Foundation
import XCTest
@testable import StarCore

#if !os(Windows)
/// Running a child must leave no pipe open behind it.  On Linux with Swift 6.4 the read ends stayed open, and Foundation
/// crashes a process that holds some 1,360 descriptors the next time it starts a child.
final class ChildPipeCloseTests: XCTestCase {

    private let runs = 12     // the probe takes a second a run on Linux

    private func openPipes() -> Int {
        (0..<Int32(4096)).filter { fd in
            var info = stat()
            return fstat(fd, &info) == 0 && (info.st_mode & S_IFMT) == S_IFIFO
        }.count
    }

    /// Fewer than one descriptor a run; the slack is for whatever else the test process has going.
    private func assertNoPipesLeft(_ body: () async throws -> Void) async rethrows {
        let before = openPipes()
        for _ in 0..<runs { try await body() }
        XCTAssertLessThan(openPipes() - before, runs / 2)
    }

    func testShellOutClosesItsPipes() async throws {
        try await assertNoPipesLeft { _ = try shellOut(to: "/bin/echo", arguments: ["x"]) }
    }

    func testAFailedShellOutClosesItsPipes() async {
        await assertNoPipesLeft { XCTAssertNil(try? shellOut(to: "/bin/sh", arguments: ["-c", "exit 3"])) }
    }

    func testACapabilityProbeClosesItsPipe() async {
        await assertNoPipesLeft {
            XCTAssertEqual(FFmpegCapabilities.run(executable: "/bin/echo", arguments: ["x"])?.status, 0)
        }
    }

    func testAnFFmpegRunClosesItsPipe() async throws {
        try await assertNoPipesLeft {
            let run = try FFmpegRun(arguments: [], totalFrames: nil, ffmpegPath: "/bin/echo",
                                    outputFolder: "", progress: { _, _, _ in })
            await run.exit()
            try run.finish()
        }
    }
}
#endif
