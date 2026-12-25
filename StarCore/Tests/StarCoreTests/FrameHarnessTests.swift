import XCTest
import Foundation
import StarCppBridge
@testable import StarCore

/// The harness is test infrastructure, so it needs its own tests: every later test that uses it
/// assumes a `FrameAirplaneRemover` that is genuinely wired up, and a harness that quietly built a
/// frame with no neighbours, or a config with zero image dimensions, would make those tests pass
/// against a configuration the real pipeline never produces.
final class FrameHarnessTests: FrameHarnessTestCase {

    // MARK: - the frame is really constructed

    func testAHarnessBuildsTheRequestedNumberOfFrames() async throws {
        let h = try await FrameHarness.make(frameCount: 4, named: "count")
        harness = h
        XCTAssertEqual(h.frames.count, 4)
        for (index, frame) in h.frames.enumerated() {
            XCTAssertEqual(frame.frameIndex, index,
                           "frame index must match position — ImageSequence sorts by filename, so " +
                           "unpadded names would scramble this")
        }
    }

    func testTheFrameCarriesTheImageDimensions() async throws {
        let h = try await FrameHarness.make(frameCount: 1, width: 96, height: 64, named: "dims")
        harness = h
        XCTAssertEqual(h.frame.width, 96)
        XCTAssertEqual(h.frame.height, 64)
        XCTAssertEqual(h.frame.componentsPerPixel, 3)
    }

    /// The whole reason `Processor.readImageInfo` exists: with these left at zero every op's
    /// `estimatedMemoryBytes` is zero, `reserve()` is skipped and the keypoint limiter falls back.
    /// A harness that skipped this step would exercise a configuration that never occurs in a run.
    func testTheConfigHasImageInfoApplied() async throws {
        let h = try await FrameHarness.make(frameCount: 1, width: 96, height: 64, named: "info")
        harness = h
        let config = await h.configManager.config()
        XCTAssertEqual(config.imageWidth, 96)
        XCTAssertEqual(config.imageHeight, 64)
        XCTAssertGreaterThan(config.imageBytesPerPixel, 0)
        XCTAssertEqual(config.imageBitsPerComponent, 16,
                       "frames are written 16 bit — the C++ depth conversions are depth sensitive")
    }

    /// Neighbour walking is how the horizon and alignment code finds other frames.  An unlinked
    /// chain takes the no-neighbour path everywhere, silently.
    func testTheFramesAreDoublyLinked() async throws {
        let h = try await FrameHarness.make(frameCount: 3, named: "linked")
        harness = h

        let firstPrev = await h.frames[0].getPreviousFrame()
        XCTAssertNil(firstPrev, "the first frame has no previous")
        let lastNext = await h.frames[2].getNextFrame()
        XCTAssertNil(lastNext, "the last frame has no next")

        let middleNext = await h.frames[1].getNextFrame()
        let middlePrev = await h.frames[1].getPreviousFrame()
        XCTAssertEqual(middleNext?.frameIndex, 2)
        XCTAssertEqual(middlePrev?.frameIndex, 0)
    }

    /// `allFrames` walks to the head of the chain and back down, which only works if the links are
    /// consistent in both directions.
    func testAllFramesWalksTheWholeChainFromAnyFrame() async throws {
        let h = try await FrameHarness.make(frameCount: 4, named: "walk")
        harness = h
        let fromMiddle = await h.frames[2].allFrames
        XCTAssertEqual(fromMiddle.count, 4)
        var indices: [Int] = []
        for frame in fromMiddle { indices.append(frame.frameIndex) }
        XCTAssertEqual(indices, [0, 1, 2, 3])
    }

    /// A fresh scratch tree has no final image and no outlier file, so the frame must start
    /// unprocessed — the two filesystem probes in `init` are what decide this, and a stale temp dir
    /// leaking between runs would show up here as `.complete`.
    func testAFreshFrameStartsUnprocessed() async throws {
        let h = try await FrameHarness.make(frameCount: 1, named: "state")
        harness = h
        let state = await h.frame.processingState()
        XCTAssertEqual(state, .unprocessed)
        let hasChanges = await h.frame.hasChanges()
        XCTAssertFalse(hasChanges)
    }

    func testEachFrameHasItsOwnBaseName() async throws {
        let h = try await FrameHarness.make(frameCount: 3, named: "basenames")
        harness = h
        var names: [String] = []
        for frame in h.frames { names.append(await frame.baseName) }
        XCTAssertEqual(names, ["frame_000.tiff", "frame_001.tiff", "frame_002.tiff"])
        XCTAssertEqual(Set(names).count, 3)
    }

    /// The three sub-processors are what the later tests actually drive, and each holds a *weak*
    /// back-reference to the frame set in `init`.  If that reference were nil every method on them
    /// would take its guard-and-return path.
    func testTheSubProcessorsSeeTheirFrame() async throws {
        let h = try await FrameHarness.make(frameCount: 2, named: "subprocessors")
        harness = h

        let horizonProcessor = await h.frame.horizonProcessor
        let horizonFrame = await horizonProcessor.frame
        XCTAssertNotNil(horizonFrame, "the horizon processor lost its weak frame reference")
        XCTAssertEqual(horizonFrame?.frameIndex, 0)

        let outlierProcessor = await h.frame.outlierProcessor
        let alignmentProcessor = await h.frame.alignmentProcessor
        XCTAssertEqual(horizonProcessor.frameIndex, 0)
        XCTAssertEqual(outlierProcessor.frameIndex, 0)
        XCTAssertEqual(alignmentProcessor.frameIndex, 0)
    }

    // MARK: - the frames on disk

    /// The frames must be loadable back through the normal path, at the depth they were written —
    /// this is the assumption every test that reads a frame image rests on.
    func testTheWrittenFramesLoadBackAtTheRightDepth() async throws {
        let h = try await FrameHarness.make(frameCount: 2, width: 64, height: 48, named: "disk")
        harness = h
        let filenames = await h.imageSequence.filenames
        let image = try await h.imageSequence.getImage(withName: filenames[0]).image()
        XCTAssertEqual(image.width, 64)
        XCTAssertEqual(image.height, 48)
        XCTAssertEqual(image.componentsPerPixel, 3)
        XCTAssertEqual(image.bitsPerComponent, 16)
    }

    /// Consecutive frames must differ.  The alignment code diffs neighbours; byte-identical frames
    /// would make every diff zero and hide whatever the diff is meant to find.
    func testConsecutiveFramesAreNotIdentical() async throws {
        let h = try await FrameHarness.make(frameCount: 2, width: 64, height: 48, named: "differ")
        harness = h
        let filenames = await h.imageSequence.filenames
        let first = try await h.imageSequence.getImage(withName: filenames[0]).image()
        let second = try await h.imageSequence.getImage(withName: filenames[1]).image()

        var differences = 0
        for y in stride(from: 0, to: 48, by: 4) {
            for x in stride(from: 0, to: 64, by: 4) {
                if first.intensity(atX: x, andY: y) != second.intensity(atX: x, andY: y) {
                    differences += 1
                }
            }
        }
        XCTAssertGreaterThan(differences, 0, "neighbouring frames must not be byte identical")
    }

    /// The same seed must give the same image, or a failure in a detector test would not reproduce.
    func testTheSyntheticFrameIsDeterministic() {
        let a = FrameHarness.syntheticFrame(width: 32, height: 32, horizonRow: 16, seed: 7)
        let b = FrameHarness.syntheticFrame(width: 32, height: 32, horizonRow: 16, seed: 7)
        for y in 0..<32 {
            for x in 0..<32 {
                XCTAssertEqual(a.intensity(atX: x, andY: y), b.intensity(atX: x, andY: y),
                               "seeded generation must be reproducible at (\(x),\(y))")
            }
        }
    }

    /// Sky brighter than ground is the premise every intensity-based detector relies on.
    func testTheSyntheticFrameHasABrightSkyOverDarkGround() {
        let image = FrameHarness.syntheticFrame(width: 64, height: 64, horizonRow: 32, seed: 0)

        var skyTotal = 0, groundTotal = 0
        for y in 4..<28 {          // clear of the horizon and of the star rows
            for x in 0..<64 { skyTotal += Int(image.intensity(atX: x, andY: y)) }
        }
        for y in 36..<60 {
            for x in 0..<64 { groundTotal += Int(image.intensity(atX: x, andY: y)) }
        }
        XCTAssertGreaterThan(skyTotal, groundTotal * 2,
                            "the sky must be clearly brighter than the ground")
    }

    /// The gradient is deliberate: a uniform sky over uniform ground gives the gradient and texture
    /// detectors nothing to disagree about, so the confidence weighting never gets exercised.
    func testTheSkyHasAVerticalGradient() {
        let image = FrameHarness.syntheticFrame(width: 64, height: 96, horizonRow: 64, seed: 0)
        func rowMean(_ y: Int) -> Double {
            var total = 0
            for x in 0..<64 { total += Int(image.intensity(atX: x, andY: y)) }
            return Double(total) / 64
        }
        // rows chosen away from the star rows near the top
        XCTAssertGreaterThan(rowMean(20), rowMean(55),
                            "the sky brightens towards the top")
    }

    /// A moving-camera sequence is what the homography paths are for, so the harness has to be able
    /// to produce one — the horizon has to actually be in a different place per frame.
    func testAShiftedSequenceMovesTheHorizonPerFrame() async throws {
        let h = try await FrameHarness.make(frameCount: 3, width: 64, height: 96,
                                           horizonRow: 40, shiftPerFrame: 6, named: "shift")
        harness = h
        let filenames = await h.imageSequence.filenames

        var boundaries: [Int] = []
        for filename in filenames {
            let image = try await h.imageSequence.getImage(withName: filename).image()
            // First row whose mean drops into ground territory.  `intensity` sums all three
            // channels, so the scale is 3x per-channel: the darkest sky row is ~44000 and the
            // brightest ground row ~24000, which puts the boundary comfortably either side of 30000.
            var found = -1
            for y in 0..<96 {
                var total = 0
                for x in 0..<64 { total += Int(image.intensity(atX: x, andY: y)) }
                if total / 64 < 30000 { found = y; break }
            }
            boundaries.append(found)
        }
        XCTAssertEqual(boundaries, [40, 46, 52],
                       "each frame's horizon must sit shiftPerFrame rows lower than the last")
    }

    // MARK: - masks

    /// White above, black below — the convention the whole horizon stack assumes.
    func testTheSyntheticMaskFollowsTheWhiteIsSkyConvention() {
        let mask = FrameHarness.flatMask(width: 16, height: 16, at: 8)
        XCTAssertEqual(mask.componentsPerPixel, 1)
        XCTAssertEqual(mask.bitsPerComponent, 8)
        XCTAssertEqual(mask.intensity(atX: 8, andY: 0), 255, "the top is sky, so white")
        XCTAssertEqual(mask.intensity(atX: 8, andY: 7), 255, "the last sky row")
        XCTAssertEqual(mask.intensity(atX: 8, andY: 8), 0, "the first ground row")
        XCTAssertEqual(mask.intensity(atX: 8, andY: 15), 0)
    }

    func testASlopedMaskFollowsItsPerColumnBoundary() {
        let mask = FrameHarness.syntheticMask(width: 32, height: 32) { x in 4 + x / 4 }
        for x in stride(from: 0, to: 32, by: 4) {
            let boundary = 4 + x / 4
            XCTAssertEqual(mask.intensity(atX: x, andY: boundary - 1), 255)
            XCTAssertEqual(mask.intensity(atX: x, andY: boundary), 0)
        }
    }

    /// The mask has to survive being wrapped as a `HorizonMask`, which is how it reaches every
    /// consumer — and the bounds it computes have to match the row it was built with.
    func testASyntheticMaskWrapsAsAHorizonMask() throws {
        let mask = FrameHarness.flatMask(width: 64, height: 64, at: 30)
        let horizon = try XCTUnwrap(HorizonMask(mask))
        // topY is the larger number — the first ground row — despite the name
        XCTAssertEqual(horizon.horizonTopY, 30)
        XCTAssertEqual(horizon.horizonBottomY, 29)
    }

    // MARK: - the scratch tree

    /// `ImageAccessor.init` makes every directory the config names; the harness depends on that, and
    /// on the tree being inside `root` so `cleanUp` really removes it.
    func testTheOutputTreeIsCreatedUnderRoot() async throws {
        let h = try await FrameHarness.make(frameCount: 1, named: "tree")
        harness = h
        let dir = try XCTUnwrap(h.imageAccessor.dirForImage(ofType: .original, atSize: .original))
        XCTAssertTrue(dir.hasPrefix(h.root.path),
                      "every output directory must live under the harness root so cleanUp removes it")
        XCTAssertTrue(FileManager.default.fileExists(atPath: h.config.tempOutputPath))
    }

    func testCleanUpRemovesEverything() async throws {
        let h = try await FrameHarness.make(frameCount: 2, named: "cleanup")
        let path = h.root.path
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        h.cleanUp()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path),
                       "a leaked tree makes the next run's frame look already processed")
    }

    /// Two harnesses must not share a tree — the output paths derive from the sequence dir name, and
    /// collisions would have one test's output satisfy another's "does this exist" probe.
    func testTwoHarnessesDoNotShareATree() async throws {
        let first = try await FrameHarness.make(frameCount: 1, named: "iso")
        defer { first.cleanUp() }
        let second = try await FrameHarness.make(frameCount: 1, named: "iso")
        defer { second.cleanUp() }
        XCTAssertNotEqual(first.root.path, second.root.path)
        XCTAssertNotEqual(first.config.tempOutputPath, second.config.tempOutputPath)
    }

    func testWriteScratchProducesALoadableFile() async throws {
        let h = try await FrameHarness.make(frameCount: 1, named: "scratch")
        harness = h
        let path = h.writeScratch(FrameHarness.flatMask(width: 32, height: 32, at: 16),
                                  named: "mask.tiff")
        let loaded = try XCTUnwrap(PixelatedImage(filename: path))
        XCTAssertEqual(loaded.width, 32)
        XCTAssertEqual(loaded.height, 32)
        XCTAssertTrue(path.hasPrefix(h.root.path))
    }

    // MARK: - a merge that failed, and a merge with nothing to merge

    private final class Collected<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [T] = []
        func append(_ item: T) { lock.lock(); items.append(item); lock.unlock() }
        var all: [T] { lock.lock(); defer { lock.unlock() }; return items }
    }

    /// Runs `body` with a fresh warning relay, returning what was delivered.
    private func warnings(during body: () async throws -> Void) async throws -> [StarWarning] {
        let seen = Collected<StarWarning>()
        await UnalignedFrames.shared.reset()
        await StarWarnings.shared.reset()
        await StarWarnings.shared.setMinimumInterval(0)
        await StarWarnings.shared.set { seen.append($0) }
        do {
            try await body()
        } catch {
            await StarWarnings.shared.set(handler: nil)
            await StarWarnings.shared.setMinimumInterval(30)
            throw error
        }
        await StarWarnings.shared.set(handler: nil)
        await StarWarnings.shared.setMinimumInterval(30)
        await StarWarnings.shared.reset()
        return seen.all
    }

    private func mergeHarness(named name: String) async throws -> FrameHarness {
        try await FrameHarness.make(frameCount: 3, named: name) { config, _ in
            config.horizonDetectionEnabled = false
            config.useGPUForMerge = false
        }
    }

    func testAMergeThatThrowsWritesNoOutputAndRecordsAnError() async throws {
        let h = try await mergeHarness(named: "merge-throws")
        harness = h
        let identity: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        await h.frame.set(neighborStarHomography: HomographyResultsCodable(
          for: 0,
          with: [1, 2].map {
              AlignmentWarpInfoCodable(homography: identity,
                                       alignmentState: .homographySuccess,
                                       frameIndex: $0)
          }))
        // the neighbours are there and will not decode
        for name in await h.imageSequence.filenames.dropFirst() {
            try Data("not an image".utf8).write(to: URL(fileURLWithPath: name))
        }

        let errors = Collected<String>()
        let posted = try await warnings {
            await MergeOp(frame: h.frame) { errors.append($0) }.asyncExecute()
        }

        XCTAssertEqual(errors.all.count, 1, "\(errors.all)")
        XCTAssertFalse(h.frame.outputFileExistsOnDisk(), "a failed merge writes no output")
        let state = await h.frame.processingState()
        XCTAssertNotEqual(state, .complete)
        XCTAssertEqual(posted.map(\.kind).filter { $0 == .frameFinishFailed || $0 == .nothingToAlign },
                       [.frameFinishFailed])
    }

    func testNothingToAlignWritesTheOriginalAndWarnsOnceForTheRun() async throws {
        let h = try await mergeHarness(named: "nothing-to-align")
        harness = h

        let errors = Collected<String>()
        let posted = try await warnings {
            // no homography at all, so no neighbour can be used
            for frame in h.frames.prefix(2) {
                await MergeOp(frame: frame) { errors.append($0) }.asyncExecute()
            }
        }

        XCTAssertEqual(errors.all, [])
        XCTAssertEqual(posted.map(\.kind).filter { $0 == .frameFinishFailed || $0 == .nothingToAlign },
                       [.nothingToAlign])
        for (index, frame) in h.frames.prefix(2).enumerated() {
            let path = try XCTUnwrap(h.imageAccessor.nameForImage(frameIndex: index,
                                                                  ofType: .final,
                                                                  atSize: .original))
            let output = try XCTUnwrap(PixelatedImage(filename: path))
            let filenames = await h.imageSequence.filenames
            let original = try XCTUnwrap(PixelatedImage(filename: filenames[index]))
            for x in stride(from: 0, to: original.width, by: 7) {
                XCTAssertEqual(output.intensity(atX: x, andY: 20),
                               original.intensity(atX: x, andY: 20))
            }
            let state = await frame.processingState()
            XCTAssertEqual(state, .complete)
        }
    }

    // MARK: - the merge and released outlier groups

    private static let mergeWidth = 128, mergeHeight = 96
    /// The one outlier pixel of `saveTrail`.
    private static let trailX = 64, trailY = 20

    private func uniform(_ value: UInt16) -> PixelatedImage {
        let count = Self.mergeWidth * Self.mergeHeight * 3
        let data = UnsafeMutablePointer<UInt16>.allocate(capacity: count)
        data.initialize(repeating: value, count: count)
        return PixelatedImage(mat: MatWrapper(width: Self.mergeWidth, height: Self.mergeHeight,
                                              cvType: MatWrapper.cvType(forBitsPerComponent: 16,
                                                                        componentsPerPixel: 3),
                                              bytesPerRow: Self.mergeWidth * 6,
                                              data: UnsafeMutableRawPointer(data),
                                              takeOwnership: true))!
    }

    /// Selective frames of flat 5000 whose star aligned images are flat 20000, each with one outlier
    /// group, decided remove, saved on disk and not in memory.
    private func selectiveHarness(frameCount: Int = 3, named name: String) async throws -> FrameHarness {
        let original = uniform(5000)
        let h = try await FrameHarness.make(frameCount: frameCount,
                                            frameWriter: { _ in original },
                                            named: name) { config, _ in
            config.cleanMethod = .selective
            config.horizonDetectionEnabled = false
        }
        harness = h
        for index in 0..<frameCount {
            try h.plantImage(uniform(20000), ofType: .starAligned, frameIndex: index)
            try await saveTrail(h, frameIndex: index)
        }
        return h
    }

    private func saveTrail(_ h: FrameHarness, frameIndex: Int, decided: Bool = true) async throws {
        let x = Self.trailX, y = Self.trailY
        let group = OutlierGroup(
          id: 1, size: 1, brightness: 1000,
          bounds: BoundingBox(min: Coord(x: x, y: y), max: Coord(x: x, y: y)),
          frameIndex: frameIndex,
          imageWidth: Double(Self.mergeWidth), imageHeight: Double(Self.mergeHeight),
          pixels: [1000], pixelSet: [SortablePixel(x: x, y: y, value: .sixteenBit(1000))])
        if decided { _ = await group.shouldRemove(.userSelected(true)) }
        let groups = OutlierGroups(frameIndex: frameIndex, config: h.config)
        await groups.add(group)
        try await groups.writeOutliersBinary(to: await h.frames[frameIndex].outlierProcessor.outliersDirname)
        try await groups.write(to: h.config.outlierOutputDirname)
    }

    /// Groups released between the outlier op and the merge op left the trail in a complete frame.
    func testAMergeReloadsReleasedOutlierGroupsAndRemovesTheTrail() async throws {
        let h = try await selectiveHarness(named: "merge-reload")
        let frame = h.frames[1]
        try await frame.loadOutliers(loadOnly: true)
        let released = await frame.releaseOutlierGroups()
        XCTAssertTrue(released)

        await MergeOp(frame: frame) { XCTFail("the merge failed: \($0)") }.asyncExecute()

        let state = await frame.processingState()
        XCTAssertEqual(state, .complete)
        let path = try XCTUnwrap(h.imageAccessor.nameForImage(frameIndex: 1, ofType: .final,
                                                              atSize: .original))
        let output = try XCTUnwrap(PixelatedImage(filename: path))
        XCTAssertEqual(output.intensity(atX: Self.trailX, andY: Self.trailY), 3 * 20000, "the trail is removed")
        XCTAssertEqual(output.intensity(atX: 5, andY: 90), 3 * 5000, "and nothing else")
        for neighbour in [h.frames[0], h.frames[2]] {
            let groups = await neighbour.getOutlierGroups()
            XCTAssertNotNil(groups, "the classifier's features read the neighbours' groups")
        }
    }

    func testAMergeWithNoOutliersFileFailsAndWritesNothing() async throws {
        let h = try await selectiveHarness(named: "merge-missing")
        let frame = h.frames[1]
        try OutlierGroups.removeOutliersBinary(from: await frame.outlierProcessor.outliersDirname)

        let warnings = MergeWarnings()
        // warnings of one kind are rate limited, and other tests post this one
        await StarWarnings.shared.reset()
        await StarWarnings.shared.setMinimumInterval(0)
        await StarWarnings.shared.set(handler: { warnings.append($0) })
        let errors = FrameErrorLog()
        await MergeOp(frame: frame) { errors.append($0) }.asyncExecute()
        await StarWarnings.shared.set(handler: nil)
        await StarWarnings.shared.reset()
        await StarWarnings.shared.setMinimumInterval(30)

        XCTAssertEqual(errors.elements().count, 1)
        XCTAssertEqual(warnings.values.filter { $0.kind == .frameFinishFailed }.count, 1)
        XCTAssertFalse(frame.outputFileExistsOnDisk())
        let state = await frame.processingState()
        XCTAssertNotEqual(state, .complete)
    }

    func testGroupsAreKeptWhileAMergeThatReadsThemIsPending() async throws {
        let h = try await selectiveHarness(frameCount: 4, named: "merge-hold")
        for frame in h.frames { try await frame.loadOutliers(loadOnly: true) }
        let op = MergeOp(frame: h.frames[1]) { _ in }

        for index in 0...2 {
            let released = await h.frames[index].releaseOutlierGroups()
            XCTAssertFalse(released, "the merge of frame 1 reads frame \(index)")
        }
        let far = await h.frames[3].releaseOutlierGroups()
        XCTAssertTrue(far)

        op.cancel()   // a stopped run: the op will never start its work
        let afterStop = await h.frames[1].releaseOutlierGroups()
        XCTAssertTrue(afterStop)
    }

    // MARK: - a run releases what no merge still needs

    /// Every frame's groups in memory and undecided, as after the outlier ops, with every merge built.
    private func builtMerges(named name: String) async throws -> (FrameHarness, [MergeOp]) {
        let h = try await selectiveHarness(frameCount: 4, named: name)
        for frame in h.frames {
            try await saveTrail(h, frameIndex: frame.frameIndex, decided: false)
            try await frame.loadOutliers(loadOnly: true)
        }
        let ops = h.frames.map { frame in
            MergeOp(frame: frame) { message in XCTFail("the merge failed: \(message)") }
        }
        return (h, ops)
    }

    private func runToEnd(_ op: AsyncOperation, on queue: OperationQueue) async {
        await withCheckedContinuation { continuation in
            op.completionBlock = { continuation.resume() }
            queue.addOperation(op)
        }
    }

    private func framesWithGroups(_ h: FrameHarness) async -> [Int] {
        var held: [Int] = []
        for frame in h.frames {
            if await frame.getOutlierGroups() != nil { held.append(frame.frameIndex) }
        }
        return held
    }

    func testARunReleasesGroupsTwoFramesBehindTheLastCompletedMerge() async throws {
        let (h, ops) = try await builtMerges(named: "run-release")
        let queue = OperationQueue()
        // what is still loaded after each merge: the last one done and its neighbour are read by the next
        let expected = [[0, 1, 2, 3], [1, 2, 3], [2, 3], []]
        for (op, stillLoaded) in zip(ops, expected) {
            await runToEnd(op, on: queue)
            let held = await framesWithGroups(h)
            XCTAssertEqual(held, stillLoaded, "after the merge of frame \(op.frame.frameIndex)")
        }
        let counts = await h.frames[0].releasedOutlierCounts()
        XCTAssertNotNil(counts, "a client can still show what was decided")
    }

    func testDecisionsAndOutputAreTheSameWithAndWithoutRelease() async throws {
        var results: [(decisions: [String], pixels: [Int])] = []
        for held in [true, false] {
            let (h, ops) = try await builtMerges(named: "run-same-\(held)")
            for frame in h.frames { frame.setHoldsOutlierGroups(held) }
            let queue = OperationQueue()
            for op in ops { await runToEnd(op, on: queue) }
            let loaded = await framesWithGroups(h)
            XCTAssertEqual(loaded, held ? [0, 1, 2, 3] : [])

            var decisions: [String] = []
            var pixels: [Int] = []
            for frame in h.frames {
                // the held run answers from memory, the released one from what was written to disk
                try await frame.loadOutliers(loadOnly: true)
                let groups = await frame.getOutlierGroups()
                let group = await groups?.getMembers()[1]
                decisions.append(String(describing: await group?.shouldRemove()))
                let path = try XCTUnwrap(h.imageAccessor.nameForImage(frameIndex: frame.frameIndex,
                                                                      ofType: .final, atSize: .original))
                let output = try XCTUnwrap(PixelatedImage(filename: path))
                pixels.append(Int(output.intensity(atX: Self.trailX, andY: Self.trailY)))
                pixels.append(Int(output.intensity(atX: 5, andY: 90)))
            }
            results.append((decisions, pixels))
            h.cleanUp()
        }
        XCTAssertEqual(results[0].decisions, results[1].decisions)
        XCTAssertEqual(results[0].pixels, results[1].pixels)
    }

    private func paintPath(_ h: FrameHarness, frameIndex: Int) -> String {
        "\(h.config.outlierOutputDirname)/\(frameIndex)/\(OutlierGroups.outlierGroupPaintJsonFilename)"
    }

    /// `builtMerges` with no decision file on disk, as after a run that found the groups itself.
    private func builtMergesWithoutDecisionFiles(named name: String) async throws -> (FrameHarness, [MergeOp]) {
        // the harness installs no decision tree, and these need the merges to decide something
        await currentClassifier.set(for: .all) { StubClassifier() }
        let (h, ops) = try await builtMerges(named: name)
        for index in h.frames.indices {
            try FileManager.default.removeItem(atPath: paintPath(h, frameIndex: index))
            try FileManager.default.removeItem(
              atPath: "\(h.config.outlierOutputDirname)/\(index)/\(OutlierCounts.filename)")
        }
        return (h, ops)
    }

    private func decision(_ h: FrameHarness, frameIndex: Int) async -> RemoveReason? {
        let groups = await h.frames[frameIndex].getOutlierGroups()
        return await groups?.getMembers()[1]?.shouldRemove()
    }

    /// #458: with writeOutlierGroupFiles off a run creates no decision file, and the classifier's
    /// decisions still survive a release for as long as the session lasts.
    func testARunWithoutWriteOutlierGroupFilesLeavesNoDecisionFile() async throws {
        let (h, ops) = try await builtMergesWithoutDecisionFiles(named: "run-nopaint")
        await h.updateConfig { $0.writeOutlierGroupFiles = false }
        let queue = OperationQueue()
        for op in ops { await runToEnd(op, on: queue) }
        let loaded = await framesWithGroups(h)
        XCTAssertEqual(loaded, [])

        let frame = h.frames[0]
        let paint = paintPath(h, frameIndex: 0)
        for frame in h.frames {
            XCTAssertFalse(FileManager.default.fileExists(atPath: paintPath(h, frameIndex: frame.frameIndex)))
        }

        let stored = try await OutlierGroups(
          at: 0, fromOutlierDir: "\(h.config.outlierOutputDirname)/0", config: h.config)
        let storedCount = await stored.getMembers().count
        let storedDecision = await stored.getMembers()[1]?.shouldRemove()
        XCTAssertEqual(storedCount, 1)
        XCTAssertNil(storedDecision)

        let summarized = await frame.loadOutlierCountsFromSummary()
        XCTAssertTrue(summarized)
        let afterCounts = await frame.getOutlierGroups()
        XCTAssertNil(afterCounts, "counts alone load no groups")
        XCTAssertFalse(FileManager.default.fileExists(atPath: paint))

        try await frame.loadOutliers(loadOnly: true)
        let first = await decision(h, frameIndex: 0)
        XCTAssertNotNil(first)

        let released = await frame.releaseOutlierGroups()
        XCTAssertTrue(released)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paint))
        try await frame.loadOutliers(loadOnly: true)
        let second = await decision(h, frameIndex: 0)
        XCTAssertEqual(second, first)

        // newly found groups are not the old ones, whatever their ids
        _ = await frame.releaseOutlierGroups()
        try await frame.outlierProcessor.deleteOutliers()
        try await saveTrail(h, frameIndex: 0, decided: false)
        try FileManager.default.removeItem(atPath: paint)
        try await frame.loadOutliers(loadOnly: true)
        let fresh = await decision(h, frameIndex: 0)
        XCTAssertNil(fresh)
    }

    func testARunWithWriteOutlierGroupFilesWritesTheDecisionFile() async throws {
        let (h, ops) = try await builtMergesWithoutDecisionFiles(named: "run-paint")
        await h.updateConfig { $0.writeOutlierGroupFiles = true }
        let queue = OperationQueue()
        for op in ops { await runToEnd(op, on: queue) }
        for frame in h.frames {
            XCTAssertTrue(FileManager.default.fileExists(atPath: paintPath(h, frameIndex: frame.frameIndex)))
        }
    }

    func testAReleaseWritesAUsersDecisionWithoutWriteOutlierGroupFiles() async throws {
        let (h, ops) = try await builtMergesWithoutDecisionFiles(named: "release-user")
        ops.forEach { $0.cancel() }   // no merge is coming, so nothing refuses the release
        await h.updateConfig { $0.writeOutlierGroupFiles = false }
        let frame = h.frames[3]
        let groups = await frame.getOutlierGroups()
        let member = await groups?.getMembers()[1]
        // the group directly, so the frame is not marked as edited
        _ = await member?.shouldRemove(.userSelected(false))
        // classified since the load, so the release looks at what there is to save
        await frame.outlierProcessor.applyDecisionTreeToAllOutliers(overwrite: false)

        let released = await frame.releaseOutlierGroups()
        XCTAssertTrue(released)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paintPath(h, frameIndex: 3)))
        try await frame.loadOutliers(loadOnly: true)
        let reloaded = await decision(h, frameIndex: 3)
        XCTAssertEqual(reloaded, .userSelected(false))
    }

    func testARunKeepsTheGroupsAClientHolds() async throws {
        let (h, ops) = try await builtMerges(named: "run-held")
        h.frames[1].setHoldsOutlierGroups(true)
        let queue = OperationQueue()
        for op in ops { await runToEnd(op, on: queue) }
        let loaded = await framesWithGroups(h)
        XCTAssertEqual(loaded, [1])
    }

    /// A frame already written gets no merge, so the outlier op is all that can release it.
    func testAnOutlierOpWithNoMergeToComeReleasesWhatItLoaded() async throws {
        let h = try await selectiveHarness(named: "run-outlier-only")
        await runToEnd(OutlierOp(frame: h.frames[1]) { XCTFail("outliers failed: \($0)") }, on: OperationQueue())
        let loaded = await framesWithGroups(h)
        XCTAssertEqual(loaded, [])
    }

    // MARK: - decisions newer than the finished image

    private func group(id: UInt16, x: Int, y: Int) -> OutlierGroup {
        let size = 4
        var pixelSet: Set<SortablePixel> = []
        for localY in 0..<size {
            for localX in 0..<size {
                pixelSet.insert(SortablePixel(x: x + localX, y: y + localY,
                                              value: .sixteenBit(1000)))
            }
        }
        return OutlierGroup(id: id, size: UInt(size * size), brightness: 1000,
                            bounds: BoundingBox(min: Coord(x: x, y: y),
                                                max: Coord(x: x + size - 1, y: y + size - 1)),
                            frameIndex: 0, imageWidth: 128, imageHeight: 96,
                            pixels: [UInt16](repeating: 1000, count: size * size),
                            pixelSet: pixelSet)
    }

    /// The stored state of the frame: the binaries, and the decisions when `willRemove` is given.
    private func store(_ h: FrameHarness,
                       ids: [UInt16],
                       willRemove: [UInt16: Bool]?) async throws -> OutlierGroups
    {
        let groups = OutlierGroups(frameIndex: 0, config: h.config)
        for id in ids {
            let member = group(id: id, x: 10 * Int(id), y: 10)
            if let decision = willRemove?[id] {
                _ = await member.shouldRemove(.userSelected(decision))
            }
            await groups.add(member)
        }
        try await groups.writeOutliersBinary(to: await h.frame.outlierProcessor.outliersDirname)
        if willRemove != nil {
            try await groups.write(to: h.config.outlierOutputDirname)
        }
        return groups
    }

    /// A one frame sequence finished under `cleanMethod` from two stored groups, 1 and 2.
    private func finished(_ cleanMethod: CleanMethod,
                          willRemove: [UInt16: Bool]?,
                          classifierRemoves: [UInt16] = [],
                          named name: String) async throws -> FrameHarness
    {
        let h = try await FrameHarness.make(frameCount: 1, named: name)
        harness = h
        await h.updateConfig {
            $0.cleanMethod = cleanMethod
            $0.horizonDetectionEnabled = false
        }
        let image = FrameHarness.syntheticFrame(width: 128, height: 96, horizonRow: 48, seed: 3)
        try h.plantImage(image, ofType: cleanMethod == .selective ? .starAligned : .autoProcessed)
        _ = try await store(h, ids: [1, 2], willRemove: willRemove)
        try await h.frame.loadOutliers()
        // decisions a render holds in memory only
        let loaded = await h.frame.getOutlierGroups()
        for id in classifierRemoves {
            let member = await loaded?.getMembers()[id]
            _ = await member?.shouldRemove(.fromClassifier(1))
        }
        // not finish(), which follows the clean method the frame was opened with
        if cleanMethod == .selective {
            try await h.frame.finishSelective()
        } else {
            try await h.frame.finishAuto(useOutliers: true)
        }
        let state = await h.frame.processingState()
        XCTAssertEqual(state, .complete)
        return h
    }

    private func reopenedState(_ h: FrameHarness) async throws -> FrameProcessingState {
        try await h.reopenFrame().processingState()
    }

    private func outlierFile(_ h: FrameHarness, _ name: String) -> String {
        "\(h.config.outlierOutputDirname)/0/\(name)"
    }

    func testADecisionChangedAfterTheOutputWasWrittenLoadsAsUserModified() async throws {
        let h = try await finished(.selective, willRemove: [1: true, 2: false], named: "stale-flip")
        _ = try await store(h, ids: [1, 2], willRemove: [1: true, 2: true])

        let reopened = try await reopenedState(h)
        XCTAssertEqual(reopened, .userModified)

        // and the same answer after an invalidation
        let config = await h.configManager.config()
        await h.frame.resetStateFromDisk(config: config)
        let reset = await h.frame.processingState()
        XCTAssertEqual(reset, .userModified)
    }

    func testAGroupDroppedAfterTheOutputWasWrittenLoadsAsUserModified() async throws {
        let h = try await finished(.selective, willRemove: [1: true, 2: false], named: "stale-drop")
        let groups = OutlierGroups(frameIndex: 0, config: h.config)
        await groups.add(group(id: 1, x: 10, y: 10))
        try await groups.writeOutliersBinary(to: await h.frame.outlierProcessor.outliersDirname)

        let reopened = try await reopenedState(h)
        XCTAssertEqual(reopened, .userModified)
    }

    func testAnOutputWithNoRecordLoadsAsComplete() async throws {
        let h = try await finished(.selective, willRemove: [1: true, 2: false], named: "stale-norecord")
        try FileManager.default.removeItem(atPath: outlierFile(h, "output_decisions.json"))
        _ = try await store(h, ids: [1, 2], willRemove: [1: false, 2: true])

        let reopened = try await reopenedState(h)
        XCTAssertEqual(reopened, .complete)
    }

    func testASavedFrameReopensAsComplete() async throws {
        let h = try await finished(.selective, willRemove: [1: true, 2: false], named: "stale-saved")
        let reopened = try await reopenedState(h)
        XCTAssertEqual(reopened, .complete)
    }

    /// With writeOutlierGroupFiles off a render writes no decisions; a client can store them,
    /// or an empty set of them, later.
    func testDecisionsFirstStoredAfterTheRenderLeaveItComplete() async throws {
        let h = try await finished(.selective, willRemove: nil, classifierRemoves: [1],
                                   named: "stale-nopaint")
        let paint = outlierFile(h, OutlierGroups.outlierGroupPaintJsonFilename)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paint),
                       "a finish must not create the decision file")

        let unchanged = try await reopenedState(h)
        XCTAssertEqual(unchanged, .complete)

        _ = try await store(h, ids: [1, 2], willRemove: [:])
        XCTAssertTrue(FileManager.default.fileExists(atPath: paint))
        let empty = try await reopenedState(h)
        XCTAssertEqual(empty, .complete)

        await h.frame.writeOutliersRemoveReasons()
        let stored = try await reopenedState(h)
        XCTAssertEqual(stored, .complete)
    }

    func testASavedAutomaticFrameReopensAsCompleteUntilADecisionChanges() async throws {
        let h = try await finished(.automatic(true), willRemove: [1: false, 2: true],
                                   named: "stale-auto")
        let saved = try await reopenedState(h)
        XCTAssertEqual(saved, .complete)

        _ = try await store(h, ids: [1, 2], willRemove: [1: true, 2: true])
        let changed = try await reopenedState(h)
        XCTAssertEqual(changed, .userModified)
    }
}

private final class MergeWarnings: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [StarWarning] = []
    func append(_ w: StarWarning) { lock.lock(); storage.append(w); lock.unlock() }
    var values: [StarWarning] { lock.lock(); defer { lock.unlock() }; return storage }
}
