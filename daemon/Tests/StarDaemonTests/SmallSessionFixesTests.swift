import XCTest
import Foundation
import StarCore
import StarCppBridge
import StarDaemonMessages
@testable import StardLib

/// Clearing one frame's horizon, a neighbour override during a run, and `ignore_lower_pixels` at open.
final class SmallSessionFixesTests: XCTestCase {

    private var scratch = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("stard-small-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch.appendingPathComponent("seq"), withIntermediateDirectories: true)
        for n in 0..<3 {
            let side = 8
            let data = UnsafeMutablePointer<UInt8>.allocate(capacity: side * side * 3)
            for i in 0..<(side * side * 3) { data[i] = UInt8((i * 7 + n) % 256) }
            let mat = MatWrapper(width: side, height: side,
                                 cvType: MatWrapper.cvType(forBitsPerComponent: 8, componentsPerPixel: 3),
                                 bytesPerRow: side * 3, data: UnsafeMutableRawPointer(data), takeOwnership: true)
            mat.write(to: scratch.appendingPathComponent("seq/frame\(n).tif").path)
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    private func makeSession() async throws -> Session {
        let dir = scratch.appendingPathComponent("seq")
        let sequence = try ImageSequence(dirname: dir.path, supportedImageFileTypes: [".tif"])
        let info = try await sequence.getImageInfo()
        var config = Config()
        config.useGPUForMerge = false
        config.outputPath = scratch.appendingPathComponent("output").path
        config.tempOutputPath = scratch.appendingPathComponent("temp").path
        config.imageSequencePath = scratch.path
        config.imageSequenceDirname = "seq"
        let finalConfig = config
        let configPath = scratch.appendingPathComponent("config.json").path
        let configManager = await MainActor.run { ConfigManager(configFilename: configPath, config: finalConfig) }
        let session = Session(sessionID: "s", scratchSessionDir: scratch.appendingPathComponent("session").path,
                              configJsonPath: configPath, configManager: configManager,
                              imageSequence: sequence, imageInfo: info)
        try await session.buildFrameGraph()
        return session
    }

    // MARK: - ClearReference

    func testClearingOneFramesHorizonLeavesTheSharedReference() async throws {
        let session = try await makeSession()
        let first = await session.frame(at: 0)
        let frame = try XCTUnwrap(first)
        let config = await session.config()
        let dir = try XCTUnwrap(config.dirForImage(ofType: .userHorizon, atSize: .original))
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let shared = "\(dir)/\(StaticReferenceHorizon.paintedName)"
        let own = try XCTUnwrap(frame.imageAccessor.ownUserHorizonPaths(frameIndex: 0).first)
        XCTAssertNotEqual(own, shared)
        for path in [shared, own] { XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: Data([1]))) }
        let sessions = SessionManager(scratchRoot: scratch.path)
        await sessions.add(session: session)

        var req = Star_V1_ClearReferenceHorizonRequest()
        req.sessionID = "s"
        // twice: the second time the frame has no file of its own left, which is when the shared one was taken
        for _ in 0..<2 {
            let transport = StdioTransport()
            await HorizonHandlers.clearReference(id: 1, payload: try req.serializedData(),
                                                 transport: transport, sessions: sessions)
            let reply = await transport.firstQueuedEnvelope()
            XCTAssertNotEqual(reply?.kind, .error, reply?.error ?? "")
            XCTAssertFalse(FileManager.default.fileExists(atPath: own))
            XCTAssertTrue(FileManager.default.fileExists(atPath: shared))
        }

        req.clearGlobal_p = true
        await HorizonHandlers.clearReference(id: 2, payload: try req.serializedData(),
                                             transport: StdioTransport(), sessions: sessions)
        XCTAssertFalse(FileManager.default.fileExists(atPath: shared))
        await session.close()
    }

    // MARK: - SetNeighborOverride

    func testANeighbourOverrideDuringARunIsRefusedAndChangesNothing() async throws {
        let session = try await makeSession()
        let first = await session.frame(at: 0)
        let frame = try XCTUnwrap(first)
        await session.startProcessing()
        await session.pauseProcessing()   // the run stays going
        let running = await session.isRunInProgress
        XCTAssertTrue(running)

        for kind in [Session.NeighborKind.aligned, .static] {
            do {
                _ = try await session.setNeighborOverride(of: frame, kind: kind, count: 3)
                XCTFail("\(kind) was not refused")
            } catch Session.SessionError.runInProgress {
            }
        }
        let config = await session.config()
        XCTAssertTrue(config.alignedNeighborFrameOverrides.isEmpty)
        XCTAssertTrue(config.staticNeighborFrameOverrides.isEmpty)

        await session.cancelProcessing()
        await session.close()
    }

    // MARK: - ignore_lower_pixels

    private func request(ignoring lines: Int32) -> Star_V1_Config {
        var proto = Star_V1_Config()
        proto.outputPath = scratch.appendingPathComponent("opened").path
        proto.ignoreLowerPixels = lines
        return proto
    }

    private func assertIgnoreLowerPixels(open: (Star_V1_Config) async throws -> Session) async throws {
        let unset = Config().ignoreLowerPixels
        // a first open, then reopens of the config it saved
        for (asked, expected) in [(Int32(-1), unset), (0, unset), (5, 5), (-1, 5), (0, 5), (7, 7)] {
            let session = try await open(request(ignoring: asked))
            let applied = await session.config().ignoreLowerPixels
            XCTAssertEqual(applied, expected, "asked \(asked)")
            await session.close()
        }
        // and a positive value on a first open
        try FileManager.default.removeItem(at: scratch.appendingPathComponent("opened"))
        let session = try await open(request(ignoring: 6))
        let applied = await session.config().ignoreLowerPixels
        XCTAssertEqual(applied, 6)
        await session.close()
    }

    func testIgnoreLowerPixelsWhenOpeningASequence() async throws {
        let dir = scratch.appendingPathComponent("seq").path
        let sessionDir = scratch.appendingPathComponent("session").path
        try await assertIgnoreLowerPixels {
            try await Session.openSequence(sessionID: "s", scratchSessionDir: sessionDir,
                                           sequenceDir: dir, protoConfig: $0)
        }
    }

    func testIgnoreLowerPixelsWhenOpeningADecodedVideo() async throws {
        let dir = scratch.appendingPathComponent("seq").path
        let sessionDir = scratch.appendingPathComponent("session").path
        let video = VideoInfo(frameRate: .fps_24, codec: .prores, encoder: .prores,
                              pixelFormat: .yuv444p10le, muxer: .mov, hasAudio: false)
        try await assertIgnoreLowerPixels {
            try await Session.openDecodedVideo(sessionID: "s", scratchSessionDir: sessionDir, sequenceDir: dir,
                                               videoInfo: video, frameSource: nil, protoConfig: $0, openAnyway: false,
                                               report: { _ in })
        }
    }

    // MARK: - render settings

    func testReopeningAVideoKeepsTheChosenRenderSettings() async throws {
        let dir = scratch.appendingPathComponent("seq").path
        let sessionDir = scratch.appendingPathComponent("session").path
        let clip = scratch.appendingPathComponent("clip.mov").path
        try Data([1]).write(to: URL(fileURLWithPath: clip))
        let proto = request(ignoring: -1)
        func open(hasAudio: Bool) async throws -> Session {
            let video = VideoInfo(frameRate: .fps_24, codec: .prores, encoder: .prores,
                                  pixelFormat: .yuv444p10le, muxer: .mov, hasAudio: hasAudio, sourcePath: clip)
            return try await Session.openDecodedVideo(sessionID: "s", scratchSessionDir: sessionDir, sequenceDir: dir,
                                                      videoInfo: video, frameSource: nil, protoConfig: proto,
                                                      openAnyway: false, report: { _ in })
        }

        let first = try await open(hasAudio: false)
        let path = first.configJsonPath
        await first.close()

        var chosen = try Config.read(fromJsonFilename: path)
        chosen.frameRate = .fps_30
        chosen.codec = .hevc
        chosen.encoder = .libx265
        chosen.pixelFormat = .yuv420p
        chosen.muxer = .mp4
        try JSONEncoder().encode(chosen).write(to: URL(fileURLWithPath: path))

        let second = try await open(hasAudio: true)
        let live = await second.config()
        await second.close()
        for config in [live, try Config.read(fromJsonFilename: path)] {
            XCTAssertEqual(config.frameRate, .fps_30)
            XCTAssertEqual(config.codec, .hevc)
            XCTAssertEqual(config.encoder, .libx265)
            XCTAssertEqual(config.pixelFormat, .yuv420p)
            XCTAssertEqual(config.muxer, .mp4)
            XCTAssertTrue(config.hasAudio)
        }
    }
}
