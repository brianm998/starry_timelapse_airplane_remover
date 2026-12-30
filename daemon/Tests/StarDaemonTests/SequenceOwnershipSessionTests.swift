import XCTest
import StarCore
import StarDaemonMessages
@testable import StardLib

/// The daemon on a sequence another star has: error 423 naming it, nothing written, `open_anyway` to go ahead, and no cleanup.
final class SequenceOwnershipSessionTests: XCTestCase {

    private var scratch = ""
    private var sequenceDir = ""

    override func setUpWithError() throws {
        scratch = try makeScratchDir()
        sequenceDir = try makeSequence(in: scratch, frames: 3)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: scratch) }

    private var settings: Star_V1_Config {
        var config = Star_V1_Config()
        config.outputPath = "\(scratch)/output"
        return config
    }

    private var working: String { "\(scratch)/output/star_temp_seq" }

    private func open(_ name: String, openAnyway: Bool = false) async throws -> Session {
        try await Session.openSequence(sessionID: name, scratchSessionDir: "\(scratch)/\(name)", sequenceDir: sequenceDir,
                                       protoConfig: settings, openAnyway: openAnyway)
    }

    func testAnotherOwnerRefusesTheOpenAndTheConfigIsUntouched() async throws {
        let first = try await open("s1")
        let path = first.configJsonPath
        await first.close()
        let before = try Data(contentsOf: URL(fileURLWithPath: path))
        let other = try XCTUnwrap(SequenceOwnership.holdAsAnotherProcess(folder: working, client: .cli))
        defer { other.release() }

        do {
            _ = try await open("s2")
            XCTFail("the open should have been refused")
        } catch let refusal as SequenceInUse {
            XCTAssertEqual(refusal.client, .cli)
        }
        do {
            _ = try await Session.openConfig(sessionID: "s3", scratchSessionDir: "\(scratch)/s3", configPath: path)
            XCTFail("the open should have been refused")
        } catch is SequenceInUse {}
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), before)

        let anyway = try await open("s4", openAnyway: true)
        await anyway.close()
    }

    func testOneDaemonMayOpenASequenceTwice() async throws {
        let first = try await open("s1")
        let second = try await open("s2")
        await first.close()
        XCTAssertTrue(SequenceOwnership.holds(folder: working))
        await second.close()
        XCTAssertFalse(SequenceOwnership.holds(folder: working))
    }

    /// Over the wire, against a `stard` of its own: what a client is told.
    func testTheClientIsTold423AndCleanupIsRefused409() async throws {
        guard FileManager.default.fileExists(atPath: DaemonIntegrationTests.stardPath) else {
            throw XCTSkip("stard is not built")
        }
        let daemon = try DaemonProcess(binaryPath: DaemonIntegrationTests.stardPath, scratchDir: "\(scratch)/daemon")
        defer { daemon.terminate() }
        var request = Star_V1_OpenSequenceRequest()
        request.sequenceDir = sequenceDir
        request.initialConfig = settings

        let other = try XCTUnwrap(SequenceOwnership.holdAsAnotherProcess(folder: working, client: .gui))
        defer { other.release() }
        do {
            let _: Star_V1_SessionInfo = try await daemon.call(method: "Session.OpenSequence", request: request)
            XCTFail("the open should have been refused")
        } catch {
            XCTAssertEqual("\(error)", "remoteError(gui, 423)")
        }

        request.openAnyway = true
        let info: Star_V1_SessionInfo = try await daemon.call(method: "Session.OpenSequence", request: request)

        var cleanup = Star_V1_CleanupRunRequest()
        cleanup.sessionID = info.sessionID
        do {
            let _: Star_V1_CleanupRunResponse = try await daemon.call(method: "Cleanup.Run", request: cleanup)
            XCTFail("the cleanup should have been refused")
        } catch {
            XCTAssertTrue("\(error)".hasSuffix("409)"), "\(error)")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: info.configJsonPath))
    }
}
