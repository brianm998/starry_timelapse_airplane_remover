import XCTest
import StarCore
import StarCppBridge
import StarDaemonMessages
@testable import StardLib

/// `Outlier.GetFeatures` is what the client's outlier window tabulates: every decision-tree feature of each group, by name,
/// and the classifier's score.
final class OutlierFeaturesTests: XCTestCase {

    private struct FixedClassifier: NamedOutlierGroupClassifier {
        init() {}
        var type: ClassifierType { .forest(DecisionForestParams(name: "fixed", treeCount: 0, treeNames: [])) }
        var name: String { "fixed" }
        func classification(of group: ClassifiableOutlierGroup) async -> Double { 0.75 }
        func classification(of features: [OutlierGroupFeature], and values: [Double]) async -> Double { 0.75 }
    }

    /// A solid 10 x 10 box with its top-left corner at ([x], [y]) on a 1000 x 500 frame.
    private func box(id: UInt16, x: Int = 100, y: Int = 50) -> OutlierGroup {
        let bounds = BoundingBox(min: Coord(x: x, y: y), max: Coord(x: x + 9, y: y + 9))
        var pixelSet: Set<SortablePixel> = []
        for dy in 0..<10 { for dx in 0..<10 { pixelSet.insert(SortablePixel(x: x + dx, y: y + dy, value: .sixteenBit(1000))) } }
        return OutlierGroup(id: id, size: 100, brightness: 1000, bounds: bounds, frameIndex: 0,
                            imageWidth: 1000, imageHeight: 500,
                            pixels: [UInt16](repeating: 1000, count: 100), pixelSet: pixelSet)
    }

    func testARowHasEveryFeatureByName() async {
        let group = box(id: 4)
        let rows = await OutlierHandlers.featureRows(for: [group], classifier: nil)
        XCTAssertEqual(rows.count, 1)
        let row = rows[0]
        XCTAssertEqual(row.groupID, 4)
        XCTAssertEqual(Set(row.features.keys), Set(OutlierGroupFeature.allCases.map(\.rawValue)))
        for feature in OutlierGroupFeature.allCases {
            let expected = await group.decisionTreeValueAsync(for: feature)
            XCTAssertEqual(row.features[feature.rawValue], expected, "\(feature)")
        }
    }

    func testTheClassifierScoreIsReportedAndIsZeroWithoutOne() async {
        let withClassifier = await OutlierHandlers.featureRows(for: [box(id: 1)], classifier: FixedClassifier())
        XCTAssertEqual(withClassifier[0].classification, 0.75)
        let without = await OutlierHandlers.featureRows(for: [box(id: 1)], classifier: nil)
        XCTAssertEqual(without[0].classification, 0)
    }

    func testRowsComeBackInGroupIdOrder() async {
        let groups = [box(id: 30, x: 300), box(id: 7, x: 700), box(id: 12, x: 120), box(id: 2, x: 20)]
        let rows = await OutlierHandlers.featureRows(for: groups, classifier: nil)
        XCTAssertEqual(rows.map(\.groupID), [2, 7, 12, 30])
    }

    // MARK: - the decision tree on a reopened sequence

    /// Judges a group by whether it has a neighbour line in the frames either side.
    private struct NeighbourLineClassifier: NamedOutlierGroupClassifier {
        init() {}
        var type: ClassifierType { .forest(DecisionForestParams(name: "neighbour", treeCount: 0, treeNames: [])) }
        var name: String { "neighbour" }
        func classification(of group: ClassifiableOutlierGroup) async -> Double {
            await group.decisionTreeValueAsync(for: .neighborLineSizeScore) > 0 ? 1 : -1
        }
        func classification(of features: [OutlierGroupFeature], and values: [Double]) async -> Double { 0 }
    }

    /// 200 x 200 frames under `scratch`, each with one saved group that is a piece of the same diagonal line.
    private func makeSavedSequence(in scratch: URL, frameCount: Int = 3) async throws {
        let dir = scratch.appendingPathComponent("seq")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for index in 0..<frameCount {
            let side = 200
            let samples = side * side * 3
            let data = UnsafeMutablePointer<UInt16>.allocate(capacity: samples)
            data.initialize(repeating: 1000, count: samples)
            let mat = MatWrapper(width: side, height: side,
                                 cvType: MatWrapper.cvType(forBitsPerComponent: 16, componentsPerPixel: 3),
                                 bytesPerRow: side * 6, data: UnsafeMutableRawPointer(data), takeOwnership: true)
            // zero padded, so that the file order is the frame order
            mat.write(to: dir.appendingPathComponent(String(format: "frame%03d.tif", index)).path)
        }
        let session = try await openSession(in: scratch)
        let config = await session.config()
        for index in 0..<frameCount {
            let x0 = 20 + 40 * (index % 3), n = 30
            let bounds = BoundingBox(min: Coord(x: x0, y: x0), max: Coord(x: x0 + n - 1, y: x0 + n - 1))
            var pixelSet: Set<SortablePixel> = []
            var pixels = [UInt16](repeating: 0, count: n * n)
            for i in 0..<n {
                for d in 0...1 where i + d < n {
                    pixelSet.insert(SortablePixel(x: x0 + i + d, y: x0 + i, value: .sixteenBit(1000)))
                    pixels[i * n + i + d] = 1000
                }
            }
            let group = OutlierGroup(id: 1, size: UInt(pixelSet.count), brightness: 1000, bounds: bounds,
                                     frameIndex: index, imageWidth: 200, imageHeight: 200,
                                     pixels: pixels, pixelSet: pixelSet)
            let saved = OutlierGroups(frameIndex: index, config: config)
            await saved.add(group)
            try await saved.writeOutliersBinary(to: "\(config.outlierOutputDirname)/\(index)")
        }
    }

    /// A session over `scratch`'s frames with nothing loaded, as after reopening.
    private func openSession(in scratch: URL) async throws -> Session {
        let dir = scratch.appendingPathComponent("seq")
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
        return session
    }

    private func decision(_ session: Session, frame index: Int) async throws -> RemoveReason? {
        let frame = await session.frame(at: index)
        let groups = await frame?.getOutlierGroups()
        let members = await groups?.getMembers()
        let group = try XCTUnwrap(members?[1], "frame \(index) should have its group loaded")
        return await group.shouldRemove()
    }

    /// The decisions the daemon saved for a frame, read from disk (the sweep releases its frames).
    private func savedDecision(_ session: Session, frame index: Int) async throws -> RemoveReason? {
        let dir = await session.config().outlierOutputDirname
        let saved = try await OutlierGroups.loadOutlierGroupPaintData(
          from: "\(dir)/\(index)/\(OutlierGroups.outlierGroupPaintJsonFilename)")
        return saved?[1]
    }

    /// A run releases a frame's groups once no merge needs them; the frame info still carries the counts.
    func testAReleasedFramesInfoKeepsItsCounts() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("stard-released-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeSavedSequence(in: scratch)
        let session = try await openSession(in: scratch)
        let found = await session.frame(at: 1)
        let frame = try XCTUnwrap(found)
        try await frame.loadOutliers(loadOnly: true)
        let groups = await frame.getOutlierGroups()
        let group = await groups?.getMembers()[1]
        _ = await group?.shouldRemove(.userSelected(true))
        // saved outliers with no output open as unsaved, which is never released: a run's merge handles that first
        await frame.changesHandled()

        let didRelease = await frame.releaseOutlierGroups()
        XCTAssertTrue(didRelease)
        let released = await frame.getOutlierGroups()
        XCTAssertNil(released)

        let info = await Mapping.frameInfo(frame: frame, outlierGroups: released)
        XCTAssertTrue(info.outliersLoaded)
        XCTAssertEqual(info.numPositiveOutliers, 1)
        XCTAssertEqual(info.numNegativeOutliers, 0)
        XCTAssertEqual(info.numUndecidedOutliers, 0)
        XCTAssertEqual(info.numTrashOutliers, 0)
    }

    // Decisions are compared by `name`, which includes the classifier score that `RemoveReason`'s `==` ignores.

    /// Both Decision Tree commands, on a reopened sequence, decide as with all three frames loaded.
    func testAReopenedSequenceIsJudgedWithItsNeighbours() async throws {
        await currentClassifier.set(for: .all) { NeighbourLineClassifier() }
        for allFrames in [true, false] {
            let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("stard-tree-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: scratch) }
            try await makeSavedSequence(in: scratch)

            let loaded = try await openSession(in: scratch)
            for i in 0..<3 { try await loaded.frame(at: i)?.loadOutliers(loadOnly: true) }
            var expected: [RemoveReason?] = []
            for i in 0..<3 {
                await loaded.frame(at: i)?.applyDecisionTreeToAllOutliers()
                expected.append(try await decision(loaded, frame: i))
            }
            XCTAssertEqual(expected[1], .fromClassifier(1), "the middle frame's line has neighbours")

            let session = try await openSession(in: scratch)
            let sessions = SessionManager(scratchRoot: scratch.path)
            await sessions.add(session: session)
            if allFrames {
                var req = Star_V1_ApplyDecisionTreeAllFramesRequest()
                req.sessionID = "s"
                req.overwrite = true
                await OutlierHandlers.applyDecisionTreeAllFrames(id: 1, payload: try req.serializedData(),
                                                                 transport: StdioTransport(), sessions: sessions)
                for i in 0..<3 {
                    let got = try await savedDecision(session, frame: i)
                    XCTAssertEqual(got?.name, expected[i]?.name, "all frames, frame \(i)")
                }
            } else {
                var req = Star_V1_ApplyDecisionTreeRequest()
                req.sessionID = "s"
                req.frameIndex = 1
                req.overwrite = true
                await OutlierHandlers.applyDecisionTree(id: 1, payload: try req.serializedData(),
                                                        transport: StdioTransport(), sessions: sessions)
                let got = try await decision(session, frame: 1)
                XCTAssertEqual(got?.name, expected[1]?.name, "one frame")
            }
            await session.close()
        }
    }

    /// What the outlier window shows on a reopened sequence is worked out with the neighbouring frames loaded.
    func testFeaturesOfAReopenedSequenceReadTheNeighbours() async throws {
        await currentClassifier.set(for: .all) { NeighbourLineClassifier() }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("stard-features-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeSavedSequence(in: scratch)

        let session = try await openSession(in: scratch)
        let sessions = SessionManager(scratchRoot: scratch.path)
        await sessions.add(session: session)
        var req = Star_V1_GetOutlierFeaturesRequest()
        req.sessionID = "s"
        req.frameIndex = 1
        let transport = StdioTransport()
        await OutlierHandlers.getFeatures(id: 1, payload: try req.serializedData(),
                                          transport: transport, sessions: sessions)
        let reply = await transport.firstQueuedEnvelope()
        let resp = try Star_V1_OutlierFeaturesResponse(serializedBytes: try XCTUnwrap(reply?.payload))
        XCTAssertEqual(resp.rows.count, 1)
        let row = try XCTUnwrap(resp.rows.first)
        XCTAssertGreaterThan(row.features[OutlierGroupFeature.neighborLineSizeScore.rawValue] ?? 0, 0)
        XCTAssertEqual(row.classification, 1)
        await session.close()
    }

    // MARK: - the window of frames that keep their groups

    private func list(_ index: Int, _ sessions: SessionManager) async throws {
        var req = Star_V1_FrameRef()
        req.sessionID = "s"
        req.frameIndex = Int32(index)
        await OutlierHandlers.list(id: 1, payload: try req.serializedData(), transport: StdioTransport(), sessions: sessions)
    }

    private func loadedFrames(_ session: Session) async -> Set<Int> {
        var loaded: Set<Int> = []
        for index in 0..<(await session.frameCount) {
            if await session.frame(at: index)?.getOutlierGroups() != nil { loaded.insert(index) }
        }
        return loaded
    }

    func testOnlyTheFramesAroundTheOneAskedForKeepTheirGroups() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("stard-window-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeSavedSequence(in: scratch, frameCount: 50)
        let session = try await openSession(in: scratch)
        let sessions = SessionManager(scratchRoot: scratch.path)
        await sessions.add(session: session)
        let keep = OutlierMemoryWindow.keepRadius

        for index in 0..<50 { try await list(index, sessions) }
        var loaded = await loadedFrames(session)
        XCTAssertEqual(loaded, Set((49 - keep)...49))

        try await list(10, sessions)
        loaded = await loadedFrames(session)
        XCTAssertEqual(loaded, [10])
        await session.close()
    }

    func testDecisionsSurviveReleaseAndReload() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("stard-window-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await makeSavedSequence(in: scratch, frameCount: 12)
        let session = try await openSession(in: scratch)
        let sessions = SessionManager(scratchRoot: scratch.path)
        await sessions.add(session: session)

        var decisions = Star_V1_OutlierDecision()
        decisions.groupID = 1
        decisions.decision = .rrUserKeep
        var req = Star_V1_SetOutlierDecisionsRequest()
        req.sessionID = "s"
        req.frameIndex = 0
        req.decisions = [decisions]
        await OutlierHandlers.setDecisions(id: 1, payload: try req.serializedData(),
                                           transport: StdioTransport(), sessions: sessions)

        // the edit is not saved yet, so the frame keeps its groups
        try await list(11, sessions)
        var loaded = await loadedFrames(session)
        XCTAssertTrue(loaded.contains(0), "an edited frame must not be released")

        let first = await session.frame(at: 0)
        let frame = try XCTUnwrap(first)
        await frame.changesHandled() // what a save does once the edit is written
        try await list(11, sessions)
        loaded = await loadedFrames(session)
        XCTAssertFalse(loaded.contains(0))

        let info = await session.frameInfo(frame, outlierGroups: await frame.getOutlierGroups())
        XCTAssertTrue(info.outliersLoaded, "a released frame still reports its counts")
        XCTAssertEqual(info.numNegativeOutliers, 1)

        try await list(0, sessions)
        let reloaded = try await decision(session, frame: 0)
        XCTAssertEqual(reloaded?.name, RemoveReason.userSelected(false).name)
        await session.close()
    }

    func testNoGroupsGivesNoRows() async {
        let rows = await OutlierHandlers.featureRows(for: [], classifier: nil)
        XCTAssertTrue(rows.isEmpty)
    }
}
