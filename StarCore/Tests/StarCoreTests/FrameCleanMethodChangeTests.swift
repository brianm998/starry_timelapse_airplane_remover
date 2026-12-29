import XCTest
import Foundation
import StarCppBridge
@testable import StarCore

/// `FrameAirplaneRemover.set(cleanMethod:)` links the image the new method made as the frame's
/// `.final`.
///
/// It used to return before doing so unless `observer?.cleanMethod == cleanMethod`.  The gui sets
/// its `FrameObserver`'s method first, so for the gui that was always true; the daemon behind the
/// desktop client gives its frames no observer, the comparison was `nil == method`, and a change
/// of a frame's method there recorded the override and left the old final in place (parity plan L10).
final class FrameCleanMethodChangeTests: FrameHarnessTestCase {

    private func inode(_ path: String) throws -> UInt64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        return try XCTUnwrap(attributes[.systemFileNumber] as? UInt64)
    }

    private func finalPath(_ h: FrameHarness) throws -> String {
        try XCTUnwrap(h.imageAccessor.nameForImage(frameIndex: 0, ofType: .final, atSize: .original))
    }

    /// A frame with one image per method, so which of them `.final` is a hard link to says what was linked.
    private func frameWithAnImagePerMethod(named name: String) async throws
      -> (FrameHarness, auto: String, autoSelective: String, selective: String)
    {
        let h = try await FrameHarness.make(frameCount: 1, named: name)
        harness = h
        let image = FrameHarness.syntheticFrame(width: 16, height: 12, horizonRow: 6)
        let auto = try h.plantImage(image, ofType: .autoProcessed)
        let autoSelective = try h.plantImage(image, ofType: .autoSelectiveProcessed)
        let selective = try h.plantImage(image, ofType: .selectiveProcessed)
        return (h, auto, autoSelective, selective)
    }

    func testAFrameWithNoObserverHasTheNewMethodsImageLinked() async throws {
        let (h, auto, autoSelective, selective) = try await frameWithAnImagePerMethod(named: "method-no-observer")
        let observer = await h.frame.getObserver()
        XCTAssertNil(observer, "the daemon's frames have no observer; that is the case under test")

        await h.frame.set(cleanMethod: .automatic(false))
        XCTAssertEqual(try inode(try finalPath(h)), try inode(auto))

        await h.frame.set(cleanMethod: .selective)
        XCTAssertEqual(try inode(try finalPath(h)), try inode(selective))

        await h.frame.set(cleanMethod: .automatic(true))
        XCTAssertEqual(try inode(try finalPath(h)), try inode(autoSelective))
    }

    /// The gui's frames have an observer, and it makes no difference what it holds: attaching one starts a task that writes the frame's
    /// current method into it, so whether it already has the new method is a race, and the link must not depend on it.
    func testAFrameWithAnObserverIsLinkedWhateverItHolds() async throws {
        let (h, _, _, selective) = try await frameWithAnImagePerMethod(named: "method-observer")
        let observer = await MainActor.run { FrameObserver() }
        await h.frame.set(observer: observer)

        await h.frame.set(cleanMethod: .selective)

        XCTAssertEqual(try inode(try finalPath(h)), try inode(selective))
    }

    func testTheMethodIsAnOverrideInTheConfigWhetherOrNotAnythingIsLinked() async throws {
        let (h, _, _, _) = try await frameWithAnImagePerMethod(named: "method-override")

        await h.frame.set(cleanMethod: .selective, process: false)

        let config = await h.configManager.config()
        XCTAssertEqual(config.pixelReplacementOverrides[0], .selective)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try finalPath(h)),
                       "process: false only records the method; nothing is linked")
    }

    // MARK: - the rule both clients use

    func testAFrameNotAtRestOnlyRecordsTheMethod() async throws {
        let (h, _, _, _) = try await frameWithAnImagePerMethod(named: "method-not-at-rest")

        for state in [FrameProcessingState.unprocessed, .starAlignment(.start)] {
            await h.frame.set(state: state)
            let madeFinal = await h.frame.changeCleanMethod(to: .selective)

            XCTAssertFalse(madeFinal, "\(state)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: try finalPath(h)), "\(state) wrote a final")
            let after = await h.frame.processingState()
            XCTAssertEqual(after, state, "the state was left to the run")
            let config = await h.configManager.config()
            XCTAssertEqual(config.pixelReplacementOverrides[0], .selective)
        }
    }

    func testAFrameAtRestGetsItsNewFinal() async throws {
        let (h, _, _, selective) = try await frameWithAnImagePerMethod(named: "method-at-rest")
        await h.frame.set(state: .complete)

        let madeFinal = await h.frame.changeCleanMethod(to: .selective)

        XCTAssertTrue(madeFinal)
        XCTAssertEqual(try inode(try finalPath(h)), try inode(selective))
    }

    func testStartingAFrameOverRemovesBothOutlierFilesAndTheGroups() async throws {
        let h = try await automaticFrameWithAStoredKeepGroup(named: "start-over")
        let dir = await h.frame.outliersDirname
        let outliers = await h.frame.blobBinaryFilename
        let dust = await h.frame.trashBinaryFilename
        if !FileManager.default.fileExists(atPath: dust) {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: URL(fileURLWithPath: dust))
        }
        try await h.frame.loadOutliers()
        let loaded = await h.frame.getOutlierGroups()
        XCTAssertNotNil(loaded)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outliers))

        await h.frame.startOver(deleting: .outliers)

        XCTAssertFalse(FileManager.default.fileExists(atPath: outliers))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dust))
        let groups = await h.frame.getOutlierGroups()
        XCTAssertNil(groups)
    }

    // MARK: - switching to preservation with nothing in memory

    private func flat(_ value: UInt16) -> PixelatedImage {
        let count = 128 * 96 * 3
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: count)
        data.initialize(repeating: value, count: count)
        return PixelatedImage(mat: MatWrapper(width: 128, height: 96,
                                              cvType: MatWrapper.cvType(forBitsPerComponent: 16,
                                                                        componentsPerPixel: 3),
                                              bytesPerRow: 128 * 6,
                                              data: UnsafeMutableRawPointer(data),
                                              takeOwnership: true))!
    }

    /// An automatic frame: its automatic image made, one group the user keeps stored on disk, and
    /// none in memory.
    private func automaticFrameWithAStoredKeepGroup(named name: String) async throws -> FrameHarness {
        let original = flat(50000)
        let h = try await FrameHarness.make(frameCount: 1, frameWriter: { _ in original }, named: name)
        harness = h
        try h.plantImage(flat(1000), ofType: .autoProcessed)

        var pixelSet: Set<SortablePixel> = []
        for y in 20..<24 { for x in 20..<24 {
            pixelSet.insert(SortablePixel(x: x, y: y, value: .sixteenBit(1000)))
        } }
        let group = OutlierGroup(id: 1, size: 16, brightness: 1000,
                                 bounds: BoundingBox(min: Coord(x: 20, y: 20), max: Coord(x: 23, y: 23)),
                                 frameIndex: 0, imageWidth: 128, imageHeight: 96,
                                 pixels: [UInt16](repeating: 1000, count: 16), pixelSet: pixelSet)
        _ = await group.shouldRemove(.userSelected(false))
        let groups = OutlierGroups(frameIndex: 0, config: h.config)
        await groups.add(group)
        try await groups.writeOutliersBinary(to: await h.frame.outlierProcessor.outliersDirname)
        try await groups.write(to: h.config.outlierOutputDirname)

        let inMemory = await h.frame.getOutlierGroups()
        XCTAssertNil(inMemory)
        return h
    }

    func testSwitchingToPreservationLoadsTheGroupsAndRestoresTheKeptPixels() async throws {
        let h = try await automaticFrameWithAStoredKeepGroup(named: "method-preserve")

        let produced = await h.frame.set(cleanMethod: .automatic(true))

        XCTAssertTrue(produced)
        let groups = await h.frame.getOutlierGroups()
        XCTAssertNotNil(groups)
        let output = try XCTUnwrap(PixelatedImage(filename: try finalPath(h)))
        XCTAssertEqual(try output.readPixel(atX: 22, andY: 22).red, 50000, "the kept group is restored")
        XCTAssertEqual(try output.readPixel(atX: 100, andY: 80).red, 1000, "and nothing else")
        let state = await h.frame.processingState()
        XCTAssertEqual(state, .complete)
    }

    func testAPreservationSwitchThatCannotLoadOutliersWarnsAndCachesNothing() async throws {
        let h = try await FrameHarness.make(frameCount: 1, named: "method-preserve-fails")
        harness = h
        // no stored groups, and no original to find any in
        for file in try FileManager.default.contentsOfDirectory(atPath: h.sequenceDir.path) {
            try FileManager.default.removeItem(atPath: h.sequenceDir.appendingPathComponent(file).path)
        }

        let warnings = PostedWarnings()
        await StarWarnings.shared.reset()
        await StarWarnings.shared.setMinimumInterval(0)
        await StarWarnings.shared.set(handler: { warnings.add($0) })
        let produced = await h.frame.set(cleanMethod: .automatic(true))
        await StarWarnings.shared.set(handler: nil)
        await StarWarnings.shared.reset()
        await StarWarnings.shared.setMinimumInterval(30)

        XCTAssertFalse(produced)
        XCTAssertEqual(warnings.all.filter { $0.kind == .frameFinishFailed }.count, 1)
        XCTAssertFalse(h.imageAccessor.imageExists(frameIndex: 0, ofType: .autoSelectiveProcessed,
                                                   atSize: .original))
        XCTAssertFalse(h.frame.outputFileExistsOnDisk())
        let state = await h.frame.processingState()
        XCTAssertNotEqual(state, .complete)
    }

    // MARK: - switching back to a method whose image is older than the decisions

    private static let size = (width: 128, height: 96)
    private static let original: UInt16 = 50000
    private static let cleaned: UInt16 = 1000

    private func squareGroup(id: UInt16, at origin: Int) -> OutlierGroup {
        var pixelSet: Set<SortablePixel> = []
        for y in origin..<origin+8 { for x in origin..<origin+8 {
            pixelSet.insert(SortablePixel(x: x, y: y, value: .sixteenBit(1000)))
        } }
        return OutlierGroup(id: id, size: 64, brightness: 1000,
                            bounds: BoundingBox(min: Coord(x: origin, y: origin),
                                                max: Coord(x: origin+7, y: origin+7)),
                            frameIndex: 0, imageWidth: Double(Self.size.width), imageHeight: Double(Self.size.height),
                            pixels: [UInt16](repeating: 1000, count: 64), pixelSet: pixelSet)
    }

    /// A frame of `method`, with stored groups 1 (at 20,20) and 2 (at 60,60) decided as `decisions`,
    /// and what a render needs: the star aligned and automatic images, both `cleaned` all over.
    private func decidedFrame(method: CleanMethod,
                              decisions: [UInt16: RemoveReason],
                              named name: String) async throws -> FrameHarness
    {
        await currentClassifier.set(for: .all) { StubClassifier() }
        let original = flat(Self.original)
        let h = try await FrameHarness.make(frameCount: 1, frameWriter: { _ in original }, named: name,
                                            configure: { config, _ in
                                                config.cleanMethod = method
                                                config.horizonDetectionEnabled = false
                                                config.useGPUForMerge = false
                                            })
        harness = h
        try h.plantImage(flat(Self.cleaned), ofType: .starAligned)
        try h.plantImage(flat(Self.cleaned), ofType: .autoProcessed)

        let groups = OutlierGroups(frameIndex: 0, config: h.config)
        for (id, origin) in [(UInt16(1), 20), (UInt16(2), 60)] {
            let group = squareGroup(id: id, at: origin)
            if let reason = decisions[id] { _ = await group.shouldRemove(reason) }
            await groups.add(group)
        }
        try await groups.writeOutliersBinary(to: await h.frame.outlierProcessor.outliersDirname)
        try await groups.write(to: h.config.outlierOutputDirname)
        return h
    }

    /// An edit as the clients make one, finished under the method the frame is then in.
    private func editAndFinish(_ h: FrameHarness, _ decisions: [UInt16: RemoveReason]) async throws {
        try await h.frame.loadOutliers(loadOnly: true)
        try await set(decisions, on: h)
        await h.frame.markAsChanged()
        try await h.frame.saveOutliersRemoveReasons()
        try await h.frame.finish()
    }

    private func set(_ decisions: [UInt16: RemoveReason], on h: FrameHarness) async throws {
        let loaded = await h.frame.getOutlierGroups()
        let members = try await XCTUnwrap(loaded).getMembers()
        for (id, reason) in decisions { _ = await members[id]?.shouldRemove(reason) }
    }

    private func decisions(_ h: FrameHarness) async throws -> [UInt16: RemoveReason] {
        let loaded = await h.frame.getOutlierGroups()
        var result: [UInt16: RemoveReason] = [:]
        for (id, group) in try await XCTUnwrap(loaded).getMembers() {
            result[id] = await group.shouldRemove()
        }
        return result
    }

    /// The final at the middle of groups 1 and 2.
    private func finalAtGroups(_ h: FrameHarness) throws -> [UInt16] {
        let image = try XCTUnwrap(PixelatedImage(filename: try finalPath(h)))
        return try [24, 64].map { UInt16(try image.readPixel(atX: $0, andY: $0).red) }
    }

    private let before: [UInt16: RemoveReason] = [1: .userSelected(true), 2: .userSelected(false)]
    private let after: [UInt16: RemoveReason] = [1: .userSelected(false), 2: .userSelected(true)]

    /// Renders `method`, moves to `other`, flips both decisions there, and comes back.
    private func switchAwayEditAndBack(method: CleanMethod,
                                       other: CleanMethod,
                                       named name: String) async throws -> FrameHarness
    {
        let h = try await decidedFrame(method: method, decisions: before, named: name)
        let first = await h.frame.set(cleanMethod: method)
        XCTAssertTrue(first)
        await h.frame.set(cleanMethod: other)
        try await editAndFinish(h, after)
        let back = await h.frame.set(cleanMethod: method)
        XCTAssertTrue(back)
        return h
    }

    func testSwitchingBackToSelectiveRendersTheNewDecisions() async throws {
        let h = try await switchAwayEditAndBack(method: .selective, other: .automatic(true),
                                                named: "method-back-selective")
        // group 1 is now kept and group 2 removed, as a first selective render of them would be
        XCTAssertEqual(try finalAtGroups(h), [Self.original, Self.cleaned])
        let kept = try await decisions(h)
        XCTAssertEqual(kept, after, "the switch changed the user's decisions")
        let state = await h.frame.processingState()
        XCTAssertEqual(state, .complete)
    }

    func testSwitchingBackToPreservationRendersTheNewDecisions() async throws {
        let h = try await switchAwayEditAndBack(method: .automatic(true), other: .selective,
                                                named: "method-back-preserve")
        XCTAssertEqual(try finalAtGroups(h), [Self.original, Self.cleaned])
        let kept = try await decisions(h)
        XCTAssertEqual(kept, after, "the switch changed the user's decisions")
    }

    func testSwitchingBackWithAnEditNotYetSavedRendersIt() async throws {
        let h = try await decidedFrame(method: .selective, decisions: before, named: "method-back-unsaved")
        await h.frame.set(cleanMethod: .selective)
        await h.frame.set(cleanMethod: .automatic(false))
        try await h.frame.loadOutliers(loadOnly: true)
        try await set(after, on: h)
        await h.frame.markAsChanged()

        await h.frame.set(cleanMethod: .selective)

        XCTAssertEqual(try finalAtGroups(h), [Self.original, Self.cleaned])
    }

    func testRefreshingAnOutdatedImageKeepsTheClassifiersEarlierDecisions() async throws {
        // the stub calls every group a keeper, so a reclassification would lose this removal
        let earlier: [UInt16: RemoveReason] = [1: .userSelected(true), 2: .fromClassifier(1)]
        for (method, other) in [(CleanMethod.selective, CleanMethod.automatic(true)),
                                (CleanMethod.automatic(true), CleanMethod.selective)]
        {
            let h = try await decidedFrame(method: method, decisions: earlier, named: "method-back-classified")
            defer { h.cleanUp() }
            // the first image, made from the stored decisions as they are
            try await editAndFinish(h, [:])
            // only choose `other`: rendering it here would be a first render, which classifies
            await h.frame.set(cleanMethod: other, process: false)
            try await editAndFinish(h, [1: .userSelected(false)])

            await h.frame.set(cleanMethod: method)

            let now = try await decisions(h)
            XCTAssertEqual(now[2], .fromClassifier(1), "\(method)")
            XCTAssertEqual(now[1], .userSelected(false), "\(method)")
            XCTAssertEqual(try finalAtGroups(h), [Self.original, Self.cleaned], "\(method)")
        }
    }

    func testSwitchingBackWithUnchangedDecisionsLinksTheExistingImage() async throws {
        for (method, other, type) in [(CleanMethod.selective, CleanMethod.automatic(true),
                                       FrameViewMode.selectiveProcessed),
                                      (CleanMethod.automatic(true), CleanMethod.selective,
                                       FrameViewMode.autoSelectiveProcessed)]
        {
            let h = try await decidedFrame(method: method, decisions: before, named: "method-back-same")
            defer { h.cleanUp() }
            await h.frame.set(cleanMethod: method)
            let path = try XCTUnwrap(h.imageAccessor.nameForImage(frameIndex: 0, ofType: type,
                                                                  atSize: .original))
            let written = try inode(path)
            await h.frame.set(cleanMethod: other)

            await h.frame.set(cleanMethod: method)

            XCTAssertEqual(try inode(path), written, "\(method) was rendered again")
            XCTAssertEqual(try inode(try finalPath(h)), written, "\(method)")
        }
    }

    /// The render waits for the memory gate, and gives back what it booked.
    func testThePreservationRenderHoldsAMemoryReservation() async throws {
        let h = try await automaticFrameWithAStoredKeepGroup(named: "method-preserve-memory")
        let monitor = MemoryMonitor()
        await monitor.setRealityProbe(.init(processFootprint: { 0 },
                                            systemAvailable: { 64 * 1024 * 1024 * 1024 }))
        let full = await monitor.snapshot().admissionBudgetBytes
        _ = await monitor.reserve(bytes: full)
        await h.frame.setMemoryMonitor(monitor)

        let frame = h.frame
        let task = Task { await frame.set(cleanMethod: .automatic(true)) }
        var parked = false
        for _ in 0..<500 where !parked {
            parked = await monitor.snapshot().waiting == 1
            if !parked { try await Task.sleep(for: .milliseconds(10)) }
        }
        XCTAssertTrue(parked, "the render did not wait for memory")
        XCTAssertFalse(h.imageAccessor.imageExists(frameIndex: 0, ofType: .autoSelectiveProcessed,
                                                   atSize: .original))

        await monitor.release(bytes: full)
        let produced = await task.value
        XCTAssertTrue(produced)
        let reserved = await monitor.snapshot().reservedBytes
        XCTAssertEqual(reserved, 0)
    }
}

private final class PostedWarnings: @unchecked Sendable {
    private let lock = NSLock()
    private var warnings: [StarWarning] = []

    func add(_ warning: StarWarning) { lock.withLock { warnings.append(warning) } }
    var all: [StarWarning] { lock.withLock { warnings } }
}
