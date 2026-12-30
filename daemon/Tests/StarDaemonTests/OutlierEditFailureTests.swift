import XCTest
import StarCore
import StarCppBridge
import StarDaemonMessages
@testable import StardLib

/// An outlier edit that cannot be written is answered with an error, which the desktop client reports.
final class OutlierEditFailureTests: XCTestCase {

    private var scratch = URL(fileURLWithPath: "/")
    private var outliersDir = ""

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("stard-edit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch.appendingPathComponent("seq"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if !outliersDir.isEmpty {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: outliersDir)
        }
        try? FileManager.default.removeItem(at: scratch)
    }

    /// A session over one 200 x 200 frame with one stored outlier group (and, asked for, a second one in the trash),
    /// whose outliers folder is then, unless `readOnly` is false, read-only.
    private func session(trashedGroup: Bool = false, readOnly: Bool = true) async throws -> SessionManager {
        let dir = scratch.appendingPathComponent("seq")
        let side = 200
        let samples = side * side * 3
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: samples)
        data.initialize(repeating: 1000, count: samples)
        let mat = MatWrapper(width: side, height: side,
                             cvType: MatWrapper.cvType(forBitsPerComponent: 16, componentsPerPixel: 3),
                             bytesPerRow: side * 6, data: UnsafeMutableRawPointer(data), takeOwnership: true)
        mat.write(to: dir.appendingPathComponent("frame0.tif").path)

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

        var pixelSet: Set<SortablePixel> = []
        for y in 20..<30 { for x in 20..<30 { pixelSet.insert(SortablePixel(x: x, y: y, value: .sixteenBit(1000))) } }
        let group = OutlierGroup(id: 1, size: 100, brightness: 1000,
                                 bounds: BoundingBox(min: Coord(x: 20, y: 20), max: Coord(x: 29, y: 29)),
                                 frameIndex: 0, imageWidth: 200, imageHeight: 200,
                                 pixels: [UInt16](repeating: 1000, count: 100), pixelSet: pixelSet)
        let saved = OutlierGroups(frameIndex: 0, config: finalConfig)
        await saved.add(group)
        if trashedGroup {
            var trashedPixels: Set<SortablePixel> = []
            for y in 60..<70 { for x in 60..<70 { trashedPixels.insert(SortablePixel(x: x, y: y, value: .sixteenBit(1000))) } }
            await saved.dumpInTrash(OutlierGroup(id: 2, size: 100, brightness: 1000,
                                                 bounds: BoundingBox(min: Coord(x: 60, y: 60), max: Coord(x: 69, y: 69)),
                                                 frameIndex: 0, imageWidth: 200, imageHeight: 200,
                                                 pixels: [UInt16](repeating: 1000, count: 100), pixelSet: trashedPixels))
        }
        outliersDir = "\(finalConfig.outlierOutputDirname)/0"
        try await saved.writeOutliersBinary(to: outliersDir)
        try await session.frame(at: 0)?.loadOutliers(loadOnly: true)
        if readOnly {
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: outliersDir)
        }

        let sessions = SessionManager(scratchRoot: scratch.path)
        await sessions.add(session: session)
        return sessions
    }

    private func assertError(_ transport: StdioTransport, file: StaticString = #filePath, line: UInt = #line) async {
        let reply = await transport.firstQueuedEnvelope()
        XCTAssertEqual(reply?.kind, .error, file: file, line: line)
        XCTAssertTrue(reply?.error.localizedCaseInsensitiveContains("permission") ?? false,
                      reply?.error ?? "no reply", file: file, line: line)
    }

    private func areaTool(_ tool: Star_V1_OutlierAreaTool, from: Double, to: Double) async throws {
        let sessions = try await session()
        var req = Star_V1_ApplyOutlierAreaToolRequest()
        req.sessionID = "s"
        req.tool = tool
        req.startLocation.x = from
        req.startLocation.y = from
        req.endLocation.x = to
        req.endLocation.y = to
        let transport = StdioTransport()
        await OutlierHandlers.applyAreaTool(id: 1, payload: try req.serializedData(),
                                            transport: transport, sessions: sessions)
        await assertError(transport)
    }

#if !os(Windows)   // Windows has no read-only folder to fail the write
    func testAFailedTrashIsAnError() async throws {
        try await areaTool(.areaToolTrash, from: 0, to: 100)
    }

    func testAFailedRazorIsAnError() async throws {
        try await areaTool(.areaToolRazor, from: 24, to: 25)
    }
#endif

    /// Only the binaries cannot be written: the decisions beside them still can, unlike in a read-only folder.
    private func blockTheTrashFile() throws {
        let trashFile = "\(outliersDir)/\(BlobBinarySaver.trashBinaryFilename)"
        try FileManager.default.removeItem(atPath: trashFile)
        try FileManager.default.createDirectory(atPath: trashFile + "/block", withIntermediateDirectories: true)
    }

    private func setAll(_ sessions: SessionManager) async throws -> StdioTransport {
        var req = Star_V1_SetAllOutliersRequest()
        req.sessionID = "s"
        req.shouldRemove = true
        req.includingTrash = true
        let transport = StdioTransport()
        await OutlierHandlers.setAll(id: 1, payload: try req.serializedData(), transport: transport, sessions: sessions)
        return transport
    }

    func testSetAllWithTheTrashPersistsThePromotion() async throws {
        let sessions = try await session(trashedGroup: true, readOnly: false)
        let reply = try await setAll(sessions).firstQueuedEnvelope()
        XCTAssertNotNil(reply)
        XCTAssertNotEqual(reply?.kind, .error, reply?.error ?? "")

        let stored = await sessions.get(id: "s")
        let opened = try XCTUnwrap(stored)
        let reloaded = try await OutlierGroups(at: 0, fromOutlierDir: outliersDir, config: await opened.config())
        let members = Set(await reloaded.getMembers().keys)
        let trash = Set(await reloaded.getTrash().keys)
        XCTAssertEqual(members, [1, 2])
        XCTAssertEqual(trash, [])
    }

    func testAFailedPromotionWriteFromSetAllIsAnError() async throws {
        let sessions = try await session(trashedGroup: true, readOnly: false)
        try blockTheTrashFile()
        let reply = try await setAll(sessions).firstQueuedEnvelope()
        XCTAssertEqual(reply?.kind, .error)
    }

    func testAFailedPromotionWriteFromADraggedAreaIsAnError() async throws {
        let sessions = try await session(trashedGroup: true, readOnly: false)
        try blockTheTrashFile()
        var req = Star_V1_SetOutlierDecisionsInAreaRequest()
        req.sessionID = "s"
        req.shouldRemove = true
        req.includingTrash = true
        req.startIndex = 0
        req.endIndex = 0
        req.endLocation.x = 100
        req.endLocation.y = 100
        let transport = StdioTransport()
        await OutlierHandlers.setDecisionsInArea(id: 1, payload: try req.serializedData(),
                                                 transport: transport, sessions: sessions)
        let reply = await transport.firstQueuedEnvelope()
        let answer = try Star_V1_MultiFrameDecisionsResponse(serializedBytes: try XCTUnwrap(reply).payload)
        XCTAssertEqual(answer.errors.map(\.frameIndex), [0])
        XCTAssertEqual(answer.frames.map(\.frameIndex), [0], "it was changed, though not written")
    }

#if !os(Windows)   // Windows has no read-only folder to fail the write
    func testAFailedSetAllIsAnError() async throws {
        let sessions = try await session()
        var req = Star_V1_SetAllOutliersRequest()
        req.sessionID = "s"
        req.shouldRemove = true
        let transport = StdioTransport()
        await OutlierHandlers.setAll(id: 1, payload: try req.serializedData(), transport: transport, sessions: sessions)
        await assertError(transport)
    }
#endif
}
