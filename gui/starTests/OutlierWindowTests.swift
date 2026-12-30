import XCTest
import AppKit
import SwiftUI
import StarCore
import StarCppBridge
@testable import Star

/// Which frames hold full outlier groups: the current one plus or minus a radius, and the grid selection.
@MainActor
final class OutlierWindowTests: XCTestCase {
    private func sequence(frames count: Int) -> ImageSequenceViewModel {
        var config = Config()
        config.useGPUForMerge = false
        let manager = ConfigManager(configFilename: NSTemporaryDirectory() + "c851-\(UUID().uuidString).json",
                                    config: config)
        let model = ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        model.set(numberOfFrames: count)
        return model
    }

    func testWindowIsCurrentPlusOrMinusRadius() {
        let model = sequence(frames: 100)
        let r = ImageSequenceViewModel.outlierWindowRadius
        XCTAssertGreaterThanOrEqual(r, 2, "neighbours of a loaded frame must stay loaded")
        model.currentIndex = 50
        XCTAssertEqual(model.outlierWindowIndices, Set((50 - r)...(50 + r)))
        XCTAssertLessThan(model.outlierWindowIndices.count, 100)
    }

    func testWindowClampsAtTheEndsAndIncludesSelection() {
        let model = sequence(frames: 100)
        let r = ImageSequenceViewModel.outlierWindowRadius
        model.currentIndex = 0
        XCTAssertEqual(model.outlierWindowIndices, Set(0...r))
        model.selectedFrameIndices = [0, 90, 91]
        XCTAssertEqual(model.outlierWindowIndices, Set(0...r).union([90, 91]))
    }

    // MARK: - a processed fixture

    private struct Fixture {
        let model: ImageSequenceViewModel
        let frames: [FrameAirplaneRemover]
        let dir: URL
    }

    private func group(id: UInt16, at origin: Int, frameIndex: Int) -> OutlierGroup {
        let bounds = BoundingBox(min: Coord(x: origin, y: origin), max: Coord(x: origin + 3, y: origin + 3))
        var pixelSet: Set<SortablePixel> = []
        for y in origin..<(origin + 4) { for x in origin..<(origin + 4) {
            pixelSet.insert(SortablePixel(x: x, y: y, value: .sixteenBit(1000)))
        } }
        return OutlierGroup(id: id, size: 16, brightness: 1000, bounds: bounds, frameIndex: frameIndex,
                            imageWidth: 32, imageHeight: 24,
                            pixels: [UInt16](repeating: 1000, count: 16), pixelSet: pixelSet)
    }

    /// `count` real frames, each with three stored outlier groups (keep, remove, undecided), attached
    /// to a view model that has not loaded any groups yet.
    private func fixture(count: Int) async throws -> Fixture {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ow851-\(UUID().uuidString)")
        let seqDir = dir.appendingPathComponent("seq")
        try FileManager.default.createDirectory(at: seqDir, withIntermediateDirectories: true)
        for i in 0..<count {
            let rep = NSBitmapImageRep(
              bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 24, bitsPerSample: 8,
              samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            try rep.representation(using: .tiff, properties: [:])!
              .write(to: seqDir.appendingPathComponent(String(format: "frame_%03d.tiff", i)))
        }
        var config = Config(
          outputPath: dir.path, imageSequenceName: "seq", imageSequencePath: dir.path,
          writeOutlierGroupFiles: false, writeFramePreviewFiles: false,
          writeFrameProcessedPreviewFiles: false, writeFrameThumbnailFiles: false)
        config.useGPUForMerge = false
        let imageSequence = try ImageSequence(dirname: seqDir.path, supportedImageFileTypes: [".tiff"])
        let filenames = await imageSequence.filenames
        let imageInfo = try await imageSequence.getImageInfo()
        config.set(imageInfo: imageInfo)
        let manager = ConfigManager(configFilename: dir.appendingPathComponent("c.json").path, config: config)
        var names: [Int: String] = [:]
        for (i, f) in filenames.enumerated() { names[i] = removePath(fromString: f) }
        let accessor = ImageAccessor(config: config, imageSequence: imageSequence, frameIndexToBaseNameMap: names)

        var frames: [FrameAirplaneRemover] = []
        for i in 0..<count {
            let frame = try await FrameAirplaneRemover(
              with: manager, initialConfig: config,
              width: imageInfo.imageWidth, height: imageInfo.imageHeight,
              componentsPerPixel: imageInfo.componentsPerPixel, callbacks: Callbacks(),
              imageSequence: imageSequence, atIndex: i,
              outputFilename: "\(config.outputPath)/\(config.basename)",
              baseName: names[i] ?? "frame_\(i)", writeOutputFiles: false, imageAccessor: accessor)
            frames.append(frame)
        }
        for (i, frame) in frames.enumerated() {
            if i > 0 { await frame.setPreviousFrame(frames[i - 1]) }
            if i < frames.count - 1 { await frame.setNextFrame(frames[i + 1]) }
        }

        // the stored results of a processed sequence
        for (i, frame) in frames.enumerated() {
            let saved = OutlierGroups(frameIndex: i, config: config)
            let a = group(id: 1, at: 2, frameIndex: i)
            let b = group(id: 2, at: 10, frameIndex: i)
            let c = group(id: 3, at: 18, frameIndex: i)
            _ = await a.shouldRemove(.userSelected(true))
            _ = await b.shouldRemove(.userSelected(false))
            await saved.add(a); await saved.add(b); await saved.add(c)
            try await saved.writeOutliersBinary(to: await frame.outliersDirname)
            try await saved.write(to: config.outlierOutputDirname)
        }

        let model = ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        model.set(numberOfFrames: count)
        for (i, frame) in frames.enumerated() { model.frames[i].frame = frame }
        return Fixture(model: model, frames: frames, dir: dir)
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<600 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("timed out waiting for \(what)")
    }

    private func settle(_ model: ImageSequenceViewModel) async {
        model.updateOutlierWindow()
        await model.outlierWindowTask?.value
    }

    private func snapshot(_ frame: FrameAirplaneRemover) async -> [String]? {
        guard let groups = await frame.getOutlierGroups() else { return nil }
        var rows: [String] = []
        for (id, g) in await groups.members {
            rows.append("\(id) \(g.bounds) \(String(describing: await g.shouldRemove()))")
        }
        return rows.sorted()
    }

    private func loadedFrames(_ f: Fixture) async -> Set<Int> {
        var loaded: Set<Int> = []
        for (i, frame) in f.frames.enumerated() where await frame.getOutlierGroups() != nil { loaded.insert(i) }
        return loaded
    }

    /// A tap reads the frame's own group: after Remove All the view's stale copy says undecided, but the tap must see
    /// remove=true so a Remove-tool click keeps it; and it still finds the group after the frame released its groups.
    func testTapDecisionSeesRemoveAllAndSurvivesRelease() async throws {
        let f = try await fixture(count: 1)
        defer { try? FileManager.default.removeItem(at: f.dir) }
        let frame = f.frames[0]
        let stale = group(id: 3, at: 18, frameIndex: 0)   // the view's copy: undecided
        let changed = try await frame.userSelectAllOutliers(toShouldRemove: true, includingTrash: false)
        XCTAssertTrue(changed)
        var reason = await OutlierGroupView.tapDecision(frame: frame, group: stale)
        XCTAssertEqual(reason?.willRemove, true)
        XCTAssertFalse(OutlierGroupView.decisionAfterClick(reason, tool: .remove).willRemove)

        // An edited frame is never released; settle it first, as a save does. Remove All marks the frame
        // changed from a separate main-actor task, so wait for that mark to land before settling, or it
        // lands after `changesHandled` and the release is (rightly) refused.
        var marked = false
        for _ in 0..<200 {
            marked = await frame.hasChanges()
            if marked { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(marked, "Remove All marks the frame changed")
        await frame.changesHandled()
        let stillEdited = await frame.hasChanges()
        XCTAssertFalse(stillEdited)
        frame.setHoldsOutlierGroups(false)   // as once the window has moved away from it
        let didRelease = await frame.releaseOutlierGroups()
        XCTAssertTrue(didRelease)
        let released = await frame.getOutlierGroups()
        XCTAssertNil(released)
        // Group 1 is stored as removed; the view's copy of it is undecided. Only a reload from disk sees the
        // stored decision. (Group 3 would reload undecided: the settled Remove All was never saved here.)
        let staleOne = group(id: 1, at: 2, frameIndex: 0)
        reason = await OutlierGroupView.tapDecision(frame: frame, group: staleOne)
        XCTAssertEqual(reason?.willRemove, true, "reloaded, not dropped")
        let loaded = await frame.getOutlierGroups()
        XCTAssertNotNil(loaded)
    }

    /// The area sheet queues a frame for rendering only when its decision changed something in it (#4558).
    func testTheAreaSheetQueuesOnlyTheFramesItChanged() async throws {
        let f = try await fixture(count: 4)
        defer { try? FileManager.default.removeItem(at: f.dir) }
        // group 3 is stored undecided; frames 2 and 3 already hold the decision about to be applied
        for frame in f.frames[2...] {
            try await frame.loadOutliers(loadOnly: true)
            let stored = await frame.getOutlierGroups()?.members[3]
            let decided = try XCTUnwrap(stored)
            _ = await decided.shouldRemove(.userSelected(true))
        }

        for frame in f.frames {
            await MultiSelectSheetView.apply(shouldRemove: true,
                                             between: CGPoint(x: 16, y: 16), and: CGPoint(x: 23, y: 23),
                                             includingTrash: false, to: frame, in: f.model)
        }

        // queueing runs in its own task: wait for the two changed frames, then for any that should not be there
        var queued: Set<Int> = []
        for _ in 0..<200 where queued.count < 2 {
            try await Task.sleep(nanoseconds: 10_000_000)
            for frame in f.frames where await frame.savingState() != .notSaving { queued.insert(frame.frameIndex) }
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        for frame in f.frames where await frame.savingState() != .notSaving { queued.insert(frame.frameIndex) }
        XCTAssertEqual(queued, [0, 1])

        // cancel the save timers, whose frames are about to lose their folder
        for frame in f.frames { await frame.markAsChanged() }
    }

    // A1 and A2
    func testOpenLoadsGroupsOnlyInTheWindowButCountsForEveryFrame() async throws {
        let f = try await fixture(count: 12)
        defer { try? FileManager.default.removeItem(at: f.dir) }
        let r = ImageSequenceViewModel.outlierWindowRadius
        await settle(f.model)

        let loaded = await loadedFrames(f)
        XCTAssertEqual(loaded, Set(0...r), "only the window holds full groups")

        try await waitUntil("counts on every frame") {
            f.model.frames.allSatisfy { $0.frameObserver.numberOfUndecidedOutliers != nil }
        }
        for view in f.model.frames {
            XCTAssertEqual(view.frameObserver.numberOfPositiveOutliers, 1, "frame \(view.frameIndex)")
            XCTAssertEqual(view.frameObserver.numberOfNegativeOutliers, 1, "frame \(view.frameIndex)")
            XCTAssertEqual(view.frameObserver.numberOfUndecidedOutliers, 1, "frame \(view.frameIndex)")
        }
    }

    // A3
    func testMovingAwayReleasesAndReturnReloadsIdenticalGroups() async throws {
        let f = try await fixture(count: 12)
        defer { try? FileManager.default.removeItem(at: f.dir) }
        await settle(f.model)
        guard let before = await snapshot(f.frames[1]) else { return XCTFail("frame 1 should be loaded") }
        XCTAssertEqual(before.count, 3)

        f.model.currentIndex = 11
        await f.model.outlierWindowTask?.value
        let away = await snapshot(f.frames[1])
        XCTAssertNil(away, "frame 1 is outside the window and unedited")
        XCTAssertNotNil(f.model.frames[1].frameObserver.numberOfPositiveOutliers, "counts stay")

        f.model.currentIndex = 1
        await f.model.outlierWindowTask?.value
        let after = await snapshot(f.frames[1])
        XCTAssertEqual(after, before)
    }

    // A4
    func testAnEditedFrameIsNotReleased() async throws {
        let f = try await fixture(count: 12)
        defer { try? FileManager.default.removeItem(at: f.dir) }
        await settle(f.model)
        guard let groups = await f.frames[0].getOutlierGroups(),
              let g = await groups.members[1] else { return XCTFail("frame 0 should be loaded") }
        _ = await g.shouldRemove(.userSelected(false))
        await f.frames[0].markAsChanged()
        guard let edited = await snapshot(f.frames[0]) else { return XCTFail("frame 0 should be loaded") }

        f.model.currentIndex = 11
        await f.model.outlierWindowTask?.value
        let kept = await snapshot(f.frames[0])
        XCTAssertEqual(kept, edited, "an unsaved edit survives moving away")

        f.model.currentIndex = 0
        await f.model.outlierWindowTask?.value
        let back = await snapshot(f.frames[0])
        XCTAssertEqual(back, edited)
    }

    // a run releases groups no client holds, so the window and the selection are said to be held
    func testTheWindowAndSelectionHoldTheirGroupsAgainstARun() async throws {
        let f = try await fixture(count: 12)
        defer { try? FileManager.default.removeItem(at: f.dir) }
        let keep = ImageSequenceViewModel.outlierWindowRadius + 1
        func held() -> Set<Int> { Set(f.frames.indices.filter { f.frames[$0].holdsOutlierGroups }) }

        f.model.currentIndex = 5
        f.model.selectedFrameIndices = [5, 11]
        f.model.updateOutlierWindow()
        // at once, without waiting for the window to load: a run does not wait either
        XCTAssertEqual(held(), Set((5 - keep)...(5 + keep)).union([11]))

        f.model.selectedFrameIndices = [0]
        f.model.currentIndex = 0
        XCTAssertEqual(held(), Set(0...keep), "frames the window left are let go")
        await f.model.outlierWindowTask?.value
    }

    // the selection is part of the window: selecting a far frame loads it, deselecting releases it
    func testSelectingAFarFrameLoadsItsGroups() async throws {
        let f = try await fixture(count: 12)
        defer { try? FileManager.default.removeItem(at: f.dir) }
        await settle(f.model)
        let r = ImageSequenceViewModel.outlierWindowRadius
        let notYet = await snapshot(f.frames[10])
        XCTAssertNil(notYet)

        f.model.selectedFrameIndices = [0, 10]
        await f.model.outlierWindowTask?.value
        let selected = await snapshot(f.frames[10])
        XCTAssertEqual(selected?.count, 3, "a selected frame outside the window loads its groups")
        let loaded = await loadedFrames(f)
        XCTAssertEqual(loaded, Set(0...r).union([10]))

        f.model.selectedFrameIndices = [0]
        await f.model.outlierWindowTask?.value
        let dropped = await snapshot(f.frames[10])
        XCTAssertNil(dropped, "a frame dropped from the selection is released")
    }

    // playback draws no outliers, so it loads none
    func testPlayingOverFramesLoadsNoGroups() async throws {
        let f = try await fixture(count: 12)
        defer { try? FileManager.default.removeItem(at: f.dir) }

        f.model.updateOutlierWindow()   // still running when Play starts
        f.model.togglePlay()
        XCTAssertTrue(f.model.videoPlaying)
        let updates = f.model.outlierWindowUpdates
        for i in 1...8 { f.model.currentIndex = i }
        XCTAssertEqual(f.model.outlierWindowUpdates, updates, "no window update while playing")
        await f.model.outlierWindowTask?.value
        let loaded = await loadedFrames(f)
        XCTAssertEqual(loaded, [], "nothing is loaded while playing")
        f.model.stopVideo()
        await f.model.outlierWindowTask?.value
    }

    func testStoppingUpdatesTheWindowOnceAroundTheFinalFrame() async throws {
        let f = try await fixture(count: 12)
        defer { try? FileManager.default.removeItem(at: f.dir) }
        let r = ImageSequenceViewModel.outlierWindowRadius

        // stopped by the play button
        f.model.togglePlay()
        f.model.currentIndex = 8
        var updates = f.model.outlierWindowUpdates
        f.model.togglePlay()
        XCTAssertFalse(f.model.videoPlaying)
        XCTAssertEqual(f.model.outlierWindowUpdates, updates + 1)
        await f.model.outlierWindowTask?.value
        var loaded = await loadedFrames(f)
        XCTAssertEqual(loaded, Set((8 - r)...11))

        // stopping what is not playing starts nothing
        f.model.stopVideo()
        XCTAssertEqual(f.model.outlierWindowUpdates, updates + 1)

        // stopped by running off the last frame
        f.model.currentIndex = 0
        await f.model.outlierWindowTask?.value
        f.model.currentIndex = 9
        await f.model.outlierWindowTask?.value
        updates = f.model.outlierWindowUpdates
        f.model.togglePlay()
        try await waitUntil("playback to reach the end") { !f.model.videoPlaying }
        XCTAssertEqual(f.model.currentIndex, 11)
        XCTAssertEqual(f.model.outlierWindowUpdates, updates + 1)
        await f.model.outlierWindowTask?.value
        loaded = await loadedFrames(f)
        // the window, and the loaded frame just outside it that is not released yet
        XCTAssertEqual(loaded, Set((11 - r - 1)...11))
    }

    // Decision Tree, All Frames: loads each frame with its neighbours, releases the unedited ones behind
    // it, never releases an edited frame, and leaves every frame with its counts and its stored groups.
    func testApplyTreeToAllFramesReleasesBehindAndKeepsEdits() async throws {
        let f = try await fixture(count: 12)
        defer { try? FileManager.default.removeItem(at: f.dir) }
        await settle(f.model)
        let r = ImageSequenceViewModel.outlierWindowRadius
        let stored = await snapshot(f.frames[0])

        // an unsaved user edit on a frame outside the window
        try await f.frames[8].loadOutliers(loadOnly: true)
        guard let groups = await f.frames[8].getOutlierGroups(),
              let g = await groups.members[3] else { return XCTFail("frame 8 should load") }
        _ = await g.shouldRemove(.userSelected(true))
        await f.frames[8].markAsChanged()
        guard let edited = await snapshot(f.frames[8]) else { return XCTFail("frame 8 should be loaded") }

        // the fixture's groups are below minimumClassificationSize, so the tree changes no decision
        XCTAssertGreaterThan(f.model.minimumClassificationSize, 16)
        await f.model.applyDecisionTreeToAllFrames().value
        await f.model.outlierWindowTask?.value

        let loaded = await loadedFrames(f)
        // releases happen only outside radius + 1, so the sweep's frame r + 1 stays
        XCTAssertEqual(loaded, Set(0...(r + 1)).union([8]), "frames behind the sweep are released, the edited one is not")
        let kept = await snapshot(f.frames[8])
        XCTAssertEqual(kept, edited, "the edit survives the sweep")
        for i in 0..<f.frames.count where i != 8 {
            let changed = await f.frames[i].hasChanges()
            XCTAssertFalse(changed, "frame \(i): an unchanged frame is not marked")
        }
        for view in f.model.frames {
            XCTAssertNotNil(view.frameObserver.numberOfPositiveOutliers, "frame \(view.frameIndex) keeps its counts")
        }

        // a released frame comes back with its stored groups
        f.model.currentIndex = 11
        await f.model.outlierWindowTask?.value
        let back = await snapshot(f.frames[11])
        XCTAssertEqual(back, stored,"frame 11 reloads the same stored groups")
    }

    /// The rows' features read the frames either side, so the window loads them before it builds any.
    func testTheOutlierWindowLoadsTheNeighboursBeforeItsRows() async throws {
        let f = try await fixture(count: 3)
        defer { try? FileManager.default.removeItem(at: f.dir) }
        f.model.currentIndex = 1
        await f.model.outlierWindowTask?.value
        await settle(f.model)
        try await waitUntil("views on frame 1") { f.model.frames[1].outlierViews != nil }
        for i in [0, 2] {
            f.frames[i].setHoldsOutlierGroups(false)   // as once the window has moved away from it
            _ = await f.model.frames[i].unloadFullOutliers()
        }
        let released = await loadedFrames(f)
        XCTAssertEqual(released, [1])

        f.model.outlierGroupTableRows = []
        await f.model.fillOutlierGroupTableForCurrentFrame()

        let loaded = await loadedFrames(f)
        XCTAssertEqual(loaded, [0, 1, 2])
    }

    /// A click's toggle must reach the frame view model's own observer even when the frame's weak
    /// `observer` link is not attached (decision 1360).
    func testRefreshDecisionCountsReachesOwnObserverWithoutAttachedLink() async throws {
        let f = try await fixture(count: 1)
        defer { try? FileManager.default.removeItem(at: f.dir) }
        await f.model.outlierWindowTask?.value
        f.model.currentIndex = 0
        await settle(f.model)
        let direct = await f.frames[0].decisionCounts()
        XCTAssertEqual(direct?.positive, 1)
        XCTAssertEqual(direct?.negative, 1)
        XCTAssertEqual(direct?.undecided, 1)

        // the click: toggle the undecided group to keep-off (userSelected(false))
        let maybeGroups = await f.frames[0].getOutlierGroups()
        let groups = try XCTUnwrap(maybeGroups)
        let maybeThird = await groups.members[3]
        let third = try XCTUnwrap(maybeThird)
        _ = await third.shouldRemove(.userSelected(false))

        let view = f.model.frames[0]
        view.frameObserver.set(numberOfNegativeOutliers: 0)
        await f.model.refreshDecisionCounts(frameIndex: 0)
        XCTAssertEqual(view.frameObserver.numberOfNegativeOutliers, 2)
        XCTAssertEqual(view.frameObserver.numberOfUndecidedOutliers, 0)
        XCTAssertEqual(view.frameObserver.numberOfPositiveOutliers, 1)
    }

    // MARK: - overlay images

    /// What the `overlayRendered` hook saw.
    private final class Seen {
        var renders = 0
        var released = false
    }

    private func setOverlayImages(_ view: FrameViewModel) {
        view.trashImage = Image(systemName: "star")
        view.positiveOutlierImage = Image(systemName: "star")
        view.negativeOutlierImage = Image(systemName: "star")
    }

    private func assertNoOverlayImages(_ view: FrameViewModel, _ what: String,
                                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(view.trashImage, what, file: file, line: line)
        XCTAssertNil(view.positiveOutlierImage, what, file: file, line: line)
        XCTAssertNil(view.negativeOutlierImage, what, file: file, line: line)
    }

    func testUnloadDropsAllThreeOverlayImages() async throws {
        let f = try await fixture(count: 1)
        defer { try? FileManager.default.removeItem(at: f.dir) }
        await settle(f.model)
        f.frames[0].setHoldsOutlierGroups(false)   // as once the window has moved away from it
        let view = f.model.frames[0]

        setOverlayImages(view)
        let released = await view.unloadFullOutliers()
        XCTAssertTrue(released)
        assertNoOverlayImages(view, "after releasing the groups")

        // the groups are already gone
        setOverlayImages(view)
        let again = await view.unloadFullOutliers()
        XCTAssertFalse(again)
        assertNoOverlayImages(view, "with no groups to release")
    }

    func testAnOverlayResultAfterAnUnloadIsDropped() async throws {
        let f = try await fixture(count: 1)
        defer { try? FileManager.default.removeItem(at: f.dir) }
        await settle(f.model)
        f.frames[0].setHoldsOutlierGroups(false)   // as once the window has moved away from it
        let view = f.model.frames[0]

        let seen = Seen()
        view.overlayRendered = { seen.released = await view.unloadFullOutliers() }
        await view.computeSmallOutlierImage()

        XCTAssertTrue(seen.released, "the unload ran between the render and its result")
        assertNoOverlayImages(view, "the late result")
    }

    func testOneVisitComputesTheOverlaysOnce() async throws {
        let f = try await fixture(count: 1)
        defer { try? FileManager.default.removeItem(at: f.dir) }
        await settle(f.model)
        let view = f.model.frames[0]

        let seen = Seen()
        view.overlayRendered = { seen.renders += 1 }
        // the calls of a visit: two that overlap, then one more after the views are rebuilt
        async let first: Void = view.computeSmallOutlierImage()
        async let second: Void = view.computeSmallOutlierImage()
        _ = await (first, second)
        await view.setOutlierGroups()
        await view.computeSmallOutlierImage()

        XCTAssertEqual(seen.renders, 1)
        XCTAssertNotNil(view.positiveOutlierImage)
        XCTAssertNotNil(view.negativeOutlierImage)

        // a changed decision is drawn again, and an image no group needs is not made
        let maybeGroups = await f.frames[0].getOutlierGroups()
        let groups = try XCTUnwrap(maybeGroups)
        for group in await groups.members.values {
            _ = await group.shouldRemove(.userSelected(true))
        }
        await view.computeSmallOutlierImage()
        XCTAssertEqual(seen.renders, 2)
        XCTAssertNotNil(view.positiveOutlierImage)
        XCTAssertNil(view.negativeOutlierImage)
    }

    /// Holds the first load of a frame's outlier views between its read of the groups and its result.
    private final class Hold {
        var loads = 0
        var release: CheckedContinuation<Void, Never>?
        var firstReturned = false
    }

    // Load A starts, the groups change, load B starts, and A ends last: B's groups are what is shown,
    // and neither call returns before the views are up.
    func testAnOlderOutlierLoadEndingLastDoesNotReplaceANewerOne() async throws {
        let f = try await fixture(count: 1)
        defer { try? FileManager.default.removeItem(at: f.dir) }
        await settle(f.model)
        let view = f.model.frames[0]
        let maybeGroups = await f.frames[0].getOutlierGroups()
        let groups = try XCTUnwrap(maybeGroups)
        let before = await groups.getMembers()
        let trashed = try XCTUnwrap(before[3])
        view.dropOutlierViews()

        let hold = Hold()
        view.outlierViewsLoaded = {
            hold.loads += 1
            if hold.loads == 1 { await withCheckedContinuation { hold.release = $0 } }
        }
        let first = Task { @MainActor in
            await view.setOutlierGroups()
            hold.firstReturned = true
            return view.outlierViews?.map(\.name).sorted()
        }
        try await waitUntil("the first load to be held") { hold.release != nil }
        XCTAssertFalse(hold.firstReturned, "a call returns only after the outliers are set")
        XCTAssertNil(view.outlierViews)

        await groups.dumpInTrash([trashed])
        let newer = before.keys.filter { $0 != 3 }.sorted()
        await view.setOutlierGroups()
        XCTAssertEqual(view.outlierViews?.map(\.name).sorted(), newer, "set by the time the call returns")
        let shown = try XCTUnwrap(view.outlierViews)

        hold.release?.resume()
        let seenByFirst = await first.value
        XCTAssertEqual(seenByFirst, newer)
        XCTAssertEqual(view.outlierViews?.map(\.id), shown.map(\.id), "the older load puts nothing up")

        // the views shown still hear of their groups' decisions
        for outlier in shown {
            _ = await outlier.group.shouldRemove(.userSelected(true))
            XCTAssertEqual(outlier.willRemove, true)
        }
    }

    // the multi-choice sheet over more frames than the window holds keeps every frame's decisions
    func testAMultiFrameChoiceKeepsTheDecisionsOfFramesOutsideTheWindow() async throws {
        let f = try await fixture(count: 12)
        defer { try? FileManager.default.removeItem(at: f.dir) }
        await settle(f.model)
        let loaded = await loadedFrames(f)
        XCTAssertLessThan(loaded.count, f.frames.count, "some frames must have no groups in memory")

        // overlaps only group 3, the undecided one
        await MultiChoiceSheetView.apply(shouldRemove: true,
                                         overlapping: group(id: 9, at: 18, frameIndex: 0),
                                         to: f.model.frames)

        for (i, frame) in f.frames.enumerated() {
            let paint = "\(await frame.outliersDirname)/\(OutlierGroups.outlierGroupPaintJsonFilename)"
            let saved = try await OutlierGroups.loadOutlierGroupPaintData(from: paint)
            XCTAssertEqual(saved, [1: .userSelected(true), 2: .userSelected(false), 3: .userSelected(true)],
                           "frame \(i)")
        }
    }

    // A load still running when the views are taken down puts nothing back.
    func testAnOutlierLoadOvertakenByAnUnloadIsDropped() async throws {
        let f = try await fixture(count: 1)
        defer { try? FileManager.default.removeItem(at: f.dir) }
        await settle(f.model)
        let view = f.model.frames[0]
        view.outlierViewsLoaded = { view.dropOutlierViews() }

        await view.setOutlierGroups()

        XCTAssertNil(view.outlierViews)
    }
}
