import XCTest
import ArgumentParser
import StarCore
@testable import star

/// `star` on a sequence another star has: exit 1 with who has it, nothing written and nothing cleaned up.
final class SequenceOwnershipCliTests: XCTestCase {

    private var scratch = ""
    private let fm = FileManager.default

    override func setUpWithError() throws {
        scratch = fm.temporaryDirectory.appendingPathComponent("star-ownership-cli-\(UUID().uuidString)").path
        try fm.createDirectory(atPath: "\(scratch)/night", withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? fm.removeItem(atPath: scratch) }

    private var config: Config {
        var config = Config(outputPath: scratch, imageSequenceName: "night", imageSequencePath: scratch,
                            writeOutlierGroupFiles: false, writeFramePreviewFiles: false,
                            writeFrameProcessedPreviewFiles: false, writeFrameThumbnailFiles: false)
        config.useGPUForMerge = false
        return config
    }

    func testTheRefusalIsARunFailureWithAdvice() throws {
        let other = try XCTUnwrap(SequenceOwnership.holdAsAnotherProcess(folder: config.tempOutputPath, client: .desktop))
        defer { other.release() }

        XCTAssertThrowsError(try claimSequence(folder: config.tempOutputPath)) { error in
            XCTAssertEqual(StarCli.exitCode(for: error), .failure)
            XCTAssertTrue("\(error)".contains(localized("sequence_client.desktop")), "\(error)")
            XCTAssertTrue("\(error)".contains(localized("error.sequence_in_use_cli_advice")), "\(error)")
        }
    }

    func testTheCleanupAfterARunLeavesAnotherOwnersFiles() async throws {
        let working = "\(config.tempOutputPath)/keypoints/0"
        try fm.createDirectory(atPath: (working as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: URL(fileURLWithPath: working))
        let other = try XCTUnwrap(SequenceOwnership.holdAsAnotherProcess(folder: config.tempOutputPath, client: .gui))
        defer { other.release() }

        _ = await cleanUpAfterRun(config: config, configPath: "\(config.tempOutputPath)/config.json",
                                  keepTempFiles: false, frameErrors: [], rendered: nil,
                                  coveredLastFrame: true)

        XCTAssertTrue(fm.fileExists(atPath: working))
    }

    #if canImport(Darwin) || canImport(Glibc)
    /// The built binary against an owner in this process.
    func testStarExitsOneAndLeavesTheSavedConfigAlone() throws {
        let saved = "\(config.tempOutputPath)/config.json"
        try fm.createDirectory(atPath: config.tempOutputPath, withIntermediateDirectories: true)
        try config.writeJson(named: saved, overwrite: true)
        let before = try Data(contentsOf: URL(fileURLWithPath: saved))
        let other = try XCTUnwrap(SequenceOwnership.holdAsAnotherProcess(folder: config.tempOutputPath, client: .gui))
        defer { other.release() }

        for argument in ["\(scratch)/night", saved] {
            let result = try star([argument, "--no-use-gpu"])
            XCTAssertEqual(result.status, 1, result.err)
            XCTAssertTrue(result.err.contains("already open in another copy of star (Mac app)"), result.err)
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: saved)), before)
        }
    }

    private func star(_ arguments: [String]) throws -> (status: Int32, err: String) {
        #if os(macOS)
        let products = Bundle(for: SequenceOwnershipCliTests.self).bundleURL.deletingLastPathComponent()
        #else
        let products = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        #endif
        let process = Process()
        process.executableURL = products.appendingPathComponent("star")
        process.arguments = ["--language", "en"] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = scratch
        environment["CFFIXED_USER_HOME"] = scratch
        environment["STAR_USE_GPU_FOR_MERGE"] = "0"
        process.environment = environment
        let err = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = err
        try process.run()
        let text = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, text)
    }
    #endif
}
