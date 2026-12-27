import XCTest
import StarCore
import StarCppBridge
import StarDaemonMessages
@testable import StardLib

/// The label image and the trash mask hold every pixel of a group: its last row and column, and groups one pixel wide or tall.
final class OutlierImageTests: XCTestCase {

    private static let side = 200

    /// id, then the box, both ends inside it: one pixel wide, one pixel tall, and in the frame's bottom right corner.
    private static let boxes: [(UInt16, ClosedRange<Int>, ClosedRange<Int>)] = [
        (1, 10...10, 20...24),
        (2, 40...44, 50...50),
        (3, 197...199, 197...199),
    ]

    private var scratch = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("stard-paint-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch.appendingPathComponent("seq"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    private func group(_ id: UInt16, _ xs: ClosedRange<Int>, _ ys: ClosedRange<Int>) -> OutlierGroup {
        var pixelSet: Set<SortablePixel> = []
        for y in ys { for x in xs { pixelSet.insert(SortablePixel(x: x, y: y, value: .sixteenBit(1000))) } }
        return OutlierGroup(id: id, size: UInt(pixelSet.count), brightness: 1000,
                            bounds: BoundingBox(min: Coord(x: xs.lowerBound, y: ys.lowerBound),
                                                max: Coord(x: xs.upperBound, y: ys.upperBound)),
                            frameIndex: 0, imageWidth: Double(Self.side), imageHeight: Double(Self.side),
                            pixels: [UInt16](repeating: 1000, count: pixelSet.count), pixelSet: pixelSet)
    }

    /// A session over one frame with the groups of `boxes`, in the trash if `trashed`.
    private func session(trashed: Bool) async throws -> SessionManager {
        let dir = scratch.appendingPathComponent("seq")
        let side = Self.side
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

        let saved = OutlierGroups(frameIndex: 0, config: finalConfig)
        for (id, xs, ys) in Self.boxes { await saved.add(group(id, xs, ys)) }
        try await saved.writeOutliersBinary(to: "\(finalConfig.outlierOutputDirname)/0")
        let maybeFrame = await session.frame(at: 0)
        let frame = try XCTUnwrap(maybeFrame)
        try await frame.loadOutliers(loadOnly: true)
        if trashed {
            let maybeGroups = await frame.getOutlierGroups()
            let groups = try XCTUnwrap(maybeGroups)
            let members = await groups.members
            await groups.dumpInTrash(Array(members.values))
        }

        let sessions = SessionManager(scratchRoot: scratch.path)
        await sessions.add(session: session)
        return sessions
    }

    /// The non-zero pixels of the image the reply names, by position.
    private func painted(_ transport: StdioTransport) async throws -> [Int: Int] {
        let maybeReply = await transport.firstQueuedEnvelope()
        let reply = try XCTUnwrap(maybeReply)
        XCTAssertNotEqual(reply.kind, .error, reply.error)
        let ref = try Star_V1_ImageRef(serializedBytes: reply.payload)
        let mat = try XCTUnwrap(MatWrapper.load(fromFilename: ref.path))
        let base = try XCTUnwrap(mat.dataPtr)
        let bytes = mat.bitsPerComponent / 8
        var ret: [Int: Int] = [:]
        for y in 0..<mat.rows {
            for x in 0..<mat.cols {
                let offset = y * mat.step + x * bytes
                let value = bytes == 2
                    ? Int(base.load(fromByteOffset: offset, as: UInt16.self))
                    : Int(base.load(fromByteOffset: offset, as: UInt8.self))
                if value != 0 { ret[y * mat.cols + x] = value }
            }
        }
        return ret
    }

    private func expected(_ value: (UInt16) -> Int) -> [Int: Int] {
        var ret: [Int: Int] = [:]
        for (id, xs, ys) in Self.boxes {
            for y in ys { for x in xs { ret[y * Self.side + x] = value(id) } }
        }
        return ret
    }

    private func request() throws -> Data {
        var req = Star_V1_FrameRef()
        req.sessionID = "s"
        return try req.serializedData()
    }

    func testEveryPixelOfAGroupCarriesItsIdInTheLabelImage() async throws {
        let sessions = try await session(trashed: false)
        let transport = StdioTransport()
        await FrameHandlers.getOutlierLabelImage(id: 1, payload: try request(), transport: transport, sessions: sessions)
        let image = try await painted(transport)
        XCTAssertEqual(image, expected { Int($0) })
    }

    func testTheTrashMaskHoldsEveryPixelOfATrashedGroup() async throws {
        let sessions = try await session(trashed: true)
        let transport = StdioTransport()
        await FrameHandlers.getOutlierTrashImage(id: 1, payload: try request(), transport: transport, sessions: sessions)
        let image = try await painted(transport)
        XCTAssertEqual(image, expected { _ in 255 })
    }

    func testAPixelPastAnEdgeDoesNotWrapIntoAnotherRow() {
        var buf = [UInt8](repeating: 0, count: 4 * 3)
        FrameHandlers.paint(group(1, 2...5, 1...3), as: 9, into: &buf, width: 4, height: 3)
        XCTAssertEqual(buf, [0, 0, 0, 0,
                             0, 0, 9, 9,
                             0, 0, 9, 9])
    }
}
