import XCTest
import StarCore
import StarCppBridge
import StarDaemonMessages
@testable import StardLib

/// A decision sent for a range of frames queues only the frames it changed for saving (#4558).
final class BulkOutlierDecisionSaveTests: XCTestCase {

    private var scratch = URL(fileURLWithPath: "/")
    private let frameCount = 10
    /// The frames that have an outlier group.
    private let grouped: Set<Int> = [2, 7]

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("stard-bulk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch.appendingPathComponent("seq"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    /// Ten 32 x 32 frames; frames 2 and 7 each have one stored, undecided group at (4,4)-(7,7).
    private func session(grouped: Set<Int>? = nil) async throws -> (SessionManager, [FrameAirplaneRemover]) {
        let dir = scratch.appendingPathComponent("seq")
        let side = 32
        let samples = side * side * 3
        for i in 0..<frameCount {
            let data = UnsafeMutablePointer<UInt16>.allocate(capacity: samples)
            data.initialize(repeating: 1000, count: samples)
            let mat = MatWrapper(width: side, height: side,
                                 cvType: MatWrapper.cvType(forBitsPerComponent: 16, componentsPerPixel: 3),
                                 bytesPerRow: side * 6, data: UnsafeMutableRawPointer(data), takeOwnership: true)
            mat.write(to: dir.appendingPathComponent("frame\(i).tif").path)
        }

        let sequence = try ImageSequence(dirname: dir.path, supportedImageFileTypes: [".tif"])
        let info = try await sequence.getImageInfo()
        var config = Config()
        config.outputPath = scratch.appendingPathComponent("output").path
        config.tempOutputPath = scratch.appendingPathComponent("temp").path
        config.imageSequenceDirname = "seq"
        config.imageSequencePath = scratch.path
        config.useGPUForMerge = false
        config.horizonDetectionEnabled = false
        config.set(imageInfo: info)
        let finalConfig = config
        let configPath = scratch.appendingPathComponent("config.json").path
        let configManager = await MainActor.run { ConfigManager(configFilename: configPath, config: finalConfig) }
        let session = Session(sessionID: "s", scratchSessionDir: scratch.appendingPathComponent("session").path,
                              configJsonPath: configPath, configManager: configManager,
                              imageSequence: sequence, imageInfo: info)
        try await session.buildFrameGraph()

        for i in grouped ?? self.grouped {
            var pixelSet: Set<SortablePixel> = []
            for y in 4..<8 { for x in 4..<8 { pixelSet.insert(SortablePixel(x: x, y: y, value: .sixteenBit(1000))) } }
            let saved = OutlierGroups(frameIndex: i, config: finalConfig)
            await saved.add(OutlierGroup(id: 1, size: 16, brightness: 1000,
                                         bounds: BoundingBox(min: Coord(x: 4, y: 4), max: Coord(x: 7, y: 7)),
                                         frameIndex: i, imageWidth: Double(side), imageHeight: Double(side),
                                         pixels: [UInt16](repeating: 1000, count: 16), pixelSet: pixelSet))
            try await saved.writeOutliersBinary(to: "\(finalConfig.outlierOutputDirname)/\(i)")
        }

        var frames: [FrameAirplaneRemover] = []
        for i in 0..<frameCount {
            let frame = await session.frame(at: i)
            frames.append(try XCTUnwrap(frame))
        }
        let sessions = SessionManager(scratchRoot: scratch.path)
        await sessions.add(session: session)
        return (sessions, frames)
    }

    /// The frames queued for saving.  Queueing runs in its own task, so this waits for `expected` frames
    /// and then a little longer for any that should not be there.
    private func queued(_ frames: [FrameAirplaneRemover], expecting expected: Int) async throws -> Set<Int> {
        func now() async -> Set<Int> {
            var found: Set<Int> = []
            for frame in frames where await frame.savingState() != .notSaving { found.insert(frame.frameIndex) }
            return found
        }
        for _ in 0..<200 where await now().count < expected {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        return await now()
    }

    /// Cancels the save timers and forgets that anything was queued.
    private func unqueue(_ frames: [FrameAirplaneRemover]) async {
        for frame in frames where await frame.savingState() != .notSaving {
            await frame.markAsChanged()
            await frame.set(frameSavingState: .notSaving)
        }
    }

    private enum Request { case area, areaOverlapping, overlapping }

    private func send(_ request: Request, to sessions: SessionManager) async throws {
        let transport = StdioTransport()
        switch request {
        case .area, .areaOverlapping:
            var req = Star_V1_SetOutlierDecisionsInAreaRequest()
            req.sessionID = "s"
            req.shouldRemove = true
            req.overlapping = request == .areaOverlapping
            req.startIndex = 0
            req.endIndex = Int32(frameCount - 1)
            req.endLocation.x = 20
            req.endLocation.y = 20
            await OutlierHandlers.setDecisionsInArea(id: 1, payload: try req.serializedData(),
                                                     transport: transport, sessions: sessions)
        case .overlapping:
            var req = Star_V1_SetOutlierDecisionsOverlappingRequest()
            req.sessionID = "s"
            req.shouldRemove = true
            req.referenceFrame = 2
            req.referenceGroupID = 1
            req.startIndex = 0
            req.endIndex = Int32(frameCount - 1)
            await OutlierHandlers.setDecisionsOverlapping(id: 1, payload: try req.serializedData(),
                                                          transport: transport, sessions: sessions)
        }
        let reply = await transport.firstQueuedEnvelope()
        XCTAssertNotNil(reply)
        XCTAssertNotEqual(reply?.kind, .error, reply?.error ?? "")
        let answer = try Star_V1_MultiFrameDecisionsResponse(serializedBytes: try XCTUnwrap(reply).payload)
        XCTAssertEqual(answer.frames.count, frameCount, "every frame looked at is answered for")
    }

    private func assertOnlyChangedFramesAreQueued(_ request: Request) async throws {
        let (sessions, frames) = try await session()
        try await send(request, to: sessions)
        let first = try await queued(frames, expecting: grouped.count)
        XCTAssertEqual(first, grouped)

        await unqueue(frames)
        try await send(request, to: sessions)
        let second = try await queued(frames, expecting: 0)
        XCTAssertEqual(second, [], "the same decision again changes nothing")
        await unqueue(frames)
    }

    private func assertTwoChangedAndOneError(_ request: Request) async throws {
        let (sessions, _) = try await session(grouped: [1, 2])
        // of frames 1 to 3, the third has a saved file that stops in the second pixel of its one group
        let opened = await sessions.get(id: "s")
        let config = try await XCTUnwrap(opened).config()
        let outliersDir = "\(config.outlierOutputDirname)/3"
        try FileManager.default.createDirectory(atPath: outliersDir, withIntermediateDirectories: true)
        let words: [UInt16] = [1, 1, 4, 5, 5, 1000, 6]
        try words.withUnsafeBufferPointer { Data(buffer: $0) }
          .write(to: URL(fileURLWithPath: "\(outliersDir)/\(BlobBinarySaver.outlierBinaryFilename)"))

        let transport = StdioTransport()
        switch request {
        case .area, .areaOverlapping:
            var req = Star_V1_SetOutlierDecisionsInAreaRequest()
            req.sessionID = "s"
            req.shouldRemove = true
            req.overlapping = request == .areaOverlapping
            req.startIndex = 1
            req.endIndex = 3
            req.endLocation.x = 20
            req.endLocation.y = 20
            await OutlierHandlers.setDecisionsInArea(id: 1, payload: try req.serializedData(),
                                                     transport: transport, sessions: sessions)
        case .overlapping:
            var req = Star_V1_SetOutlierDecisionsOverlappingRequest()
            req.sessionID = "s"
            req.shouldRemove = true
            req.referenceFrame = 2
            req.referenceGroupID = 1
            req.startIndex = 1
            req.endIndex = 3
            await OutlierHandlers.setDecisionsOverlapping(id: 1, payload: try req.serializedData(),
                                                          transport: transport, sessions: sessions)
        }
        let reply = await transport.firstQueuedEnvelope()
        XCTAssertNotEqual(reply?.kind, .error, reply?.error ?? "")
        let answer = try Star_V1_MultiFrameDecisionsResponse(serializedBytes: try XCTUnwrap(reply).payload)
        XCTAssertEqual(answer.frames.map(\.frameIndex), [1, 2], "the frames that could be read")
        XCTAssertEqual(answer.errors.map(\.frameIndex), [3])
        XCTAssertFalse(answer.errors.first?.message.isEmpty ?? true)
    }

    func testAnUnreadableFrameIsReportedBesideTheOthersInAnAreaDecision() async throws {
        try await assertTwoChangedAndOneError(.area)
    }

    func testAnUnreadableFrameIsReportedBesideTheOthersInAnOverlappingDecision() async throws {
        try await assertTwoChangedAndOneError(.overlapping)
    }

    func testAnAreaDecisionQueuesOnlyTheFramesItChanged() async throws {
        try await assertOnlyChangedFramesAreQueued(.area)
    }

    func testAnOverlappingAreaDecisionQueuesOnlyTheFramesItChanged() async throws {
        try await assertOnlyChangedFramesAreQueued(.areaOverlapping)
    }

    func testAnOverlappingDecisionQueuesOnlyTheFramesItChanged() async throws {
        try await assertOnlyChangedFramesAreQueued(.overlapping)
    }
}
