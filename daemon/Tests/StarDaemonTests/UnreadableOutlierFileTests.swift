import XCTest
import StarCore
import StarCppBridge
import StarDaemonMessages
@testable import StardLib

/// A saved outlier file that cannot be read is answered with an error naming it, never with "not ready", which the
/// desktop client takes for "nothing yet" and asks for again.
final class UnreadableOutlierFileTests: XCTestCase {

    private var scratch = URL(fileURLWithPath: "/")
    private var path = ""
    private var damaged = Data()

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("stard-unreadable-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch.appendingPathComponent("seq"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: scratch) }

    /// A session over one 32 x 32 frame whose outlier file has been cut short.
    private func session() async throws -> SessionManager {
        let dir = scratch.appendingPathComponent("seq")
        let side = 32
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

        // one blob that says it has four pixels and stops in the second
        let outliersDir = "\(finalConfig.outlierOutputDirname)/0"
        try FileManager.default.createDirectory(atPath: outliersDir, withIntermediateDirectories: true)
        path = "\(outliersDir)/\(BlobBinarySaver.outlierBinaryFilename)"
        let words: [UInt16] = [1, 1, 4, 5, 5, 1000, 6]
        damaged = words.withUnsafeBufferPointer { Data(buffer: $0) }
        try damaged.write(to: URL(fileURLWithPath: path))

        let sessions = SessionManager(scratchRoot: scratch.path)
        await sessions.add(session: session)
        return sessions
    }

    private func assertUnreadable(_ transport: StdioTransport, file: StaticString = #filePath, line: UInt = #line) async throws {
        let reply = await transport.firstQueuedEnvelope()
        XCTAssertEqual(reply?.kind, .error, file: file, line: line)
        XCTAssertNotEqual(reply?.errorCode, StdioTransport.notReadyCode, file: file, line: line)
        XCTAssertTrue(reply?.error.contains(path) ?? false, reply?.error ?? "no reply", file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), damaged, file: file, line: line)
    }

    private var frameRef: Star_V1_FrameRef {
        var ref = Star_V1_FrameRef()
        ref.sessionID = "s"
        return ref
    }

    func testRequestsForTheFrameAreAnsweredWithAnError() async throws {
        let sessions = try await session()
        let payload = try frameRef.serializedData()

        var transport = StdioTransport()
        await OutlierHandlers.list(id: 1, payload: payload, transport: transport, sessions: sessions)
        try await assertUnreadable(transport)

        transport = StdioTransport()
        await FrameHandlers.getOutlierLabelImage(id: 2, payload: payload, transport: transport, sessions: sessions)
        try await assertUnreadable(transport)

        transport = StdioTransport()
        await FrameHandlers.getOutlierTrashImage(id: 3, payload: payload, transport: transport, sessions: sessions)
        try await assertUnreadable(transport)
    }

    func testAnEditDoesNotWriteOverTheFile() async throws {
        let sessions = try await session()
        var req = Star_V1_ApplyOutlierAreaToolRequest()
        req.sessionID = "s"
        req.tool = .areaToolShovel
        req.endLocation.x = 20
        req.endLocation.y = 20
        let transport = StdioTransport()
        await OutlierHandlers.applyAreaTool(id: 1, payload: try req.serializedData(),
                                            transport: transport, sessions: sessions)
        try await assertUnreadable(transport)
    }
}
