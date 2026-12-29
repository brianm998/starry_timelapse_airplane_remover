import XCTest
import SwiftUI
import StarCore
@testable import Star

/// #1513: with the startup horizon painter up (or strokes unsaved on a static sequence) no start route begins a run.
/// Root cause it pins: no route looked at the painter, and `StaticReferenceHorizon.repairFlag` only sees disk.
final class HorizonPainterProcessingGuardTests: XCTestCase {

    func testPredicate() {
        typealias M = ImageSequenceViewModel
        XCTAssertTrue(M.horizonPainterBlocksProcessing(painterShowing: true, mode: .startup, strokesStarted: false, tripodMoving: false))
        XCTAssertTrue(M.horizonPainterBlocksProcessing(painterShowing: true, mode: .normal, strokesStarted: true, tripodMoving: false))
        XCTAssertFalse(M.horizonPainterBlocksProcessing(painterShowing: true, mode: .normal, strokesStarted: true, tripodMoving: true))
        XCTAssertFalse(M.horizonPainterBlocksProcessing(painterShowing: true, mode: .normal, strokesStarted: false, tripodMoving: false))
        XCTAssertFalse(M.horizonPainterBlocksProcessing(painterShowing: false, mode: .startup, strokesStarted: true, tripodMoving: false))
    }

    @MainActor
    private func paintingModel() throws -> (ImageSequenceViewModel, ConfigManager, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("guard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var config = Config()
        config.useGPUForMerge = false
        config.tripodHeadWasMoving = false
        let manager = ConfigManager(configFilename: directory.appendingPathComponent("config.json").path, config: config)
        let model = ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        model.horizonPainterMode = .startup
        model.isShowingHorizonPainter = true
        return (model, manager, directory)
    }

    @MainActor
    func testEveryStartRouteIsRefusedWhileThePainterIsUp() throws {
        let (model, manager, directory) = try paintingModel()
        defer { try? FileManager.default.removeItem(at: directory) }
        let routes: [(String, () -> Void)] = [
            ("processAll", { model.processAll() }),
            ("confirmStartProcessing", { model.confirmStartProcessing(autoRender: false, dontAskAgain: false) }),
            ("finishProcessingOpenedSequence", { model.finishProcessingOpenedSequence() }),
            ("restartProcessing", { model.restartProcessing() }),
            ("updateSettingsAndProcess", { model.updateSettingsAndProcess(reprocess: false) }),
        ]
        for (name, route) in routes {
            model.showErrorAlert = false
            route()
            XCTAssertFalse(model.isProcessingFrames, "\(name) started a run")
            XCTAssertFalse(model.preProcessingRenderPromptShowing, "\(name) left the render prompt up")
            if name != "restartProcessing" {   // no frames loaded: it returns before the guard
                XCTAssertTrue(model.showErrorAlert, "\(name) refused silently")
            }
        }
        XCTAssertFalse(manager.config().hasStaticReferenceHorizon)
    }

    @MainActor
    func testAfterContinueProcessingStartsWithTheFlagSet() throws {
        let (model, manager, directory) = try paintingModel()
        defer { try? FileManager.default.removeItem(at: directory) }
        model.continueToRemovalFromHorizonPainter()
        XCTAssertTrue(manager.config().hasStaticReferenceHorizon)
        model.confirmStartProcessing(autoRender: false, dontAskAgain: false)
        XCTAssertTrue(model.isProcessingFrames)
        XCTAssertTrue(manager.config().hasStaticReferenceHorizon)
    }

    /// #4531: the routes that skip `beginProcessing`.
    @MainActor
    func testTheDirectRunRoutesAreRefusedWhileThePainterIsUp() async throws {
        let (model, _, directory) = try await threeFrameModel()
        defer { try? FileManager.default.removeItem(at: directory) }
        putPainterUp(on: model)
        let frame = try XCTUnwrap(model.frames[0].frame)
        model.frames[0].outlierViews = []   // findOutliersAndRender drops these as it starts
        let generation = model.processingGeneration
        let routes: [(String, () -> Void)] = [
            ("processFrames to the end", { model.processFrames(from: 0) }),
            ("processFrames one frame", { model.processFrames(from: 0, to: 0) }),
            ("processSelectedFrames", { model.processSelectedFrames(with: .everything) }),
            ("findOutliersAndRender", { model.findOutliersAndRender(frame: frame) }),
        ]
        for (name, route) in routes {
            model.showErrorAlert = false
            model.errorMessage = ""
            route()
            XCTAssertFalse(model.isProcessingFrames, "\(name) started a run")
            XCTAssertTrue(model.showErrorAlert, "\(name) refused silently")
            XCTAssertEqual(model.errorMessage, localized("ui.horizon_painter_unsaved_blocks_processing"), name)
        }
        XCTAssertEqual(model.processingGeneration, generation)
        XCTAssertNotNil(model.frames[0].outlierViews, "findOutliersAndRender started")
    }

    @MainActor
    func testReProcessThisFrameDeletesNothingWhenRefused() async throws {
        let (model, _, directory) = try await threeFrameModel()
        defer { try? FileManager.default.removeItem(at: directory) }
        putPainterUp(on: model)
        let files = try await plantFrameFiles(on: model)

        await model.reprocessCurrentFrameFromStart()

        XCTAssertTrue(model.showErrorAlert)
        for file in files { XCTAssertTrue(FileManager.default.fileExists(atPath: file), "deleted \(file)") }
        XCTAssertNotNil(model.frames[0].outlierViews)
    }

    @MainActor
    func testWithNoPainterTheDirectRunRoutesStart() async throws {
        let (model, manager, directory) = try await threeFrameModel()
        defer { try? FileManager.default.removeItem(at: directory) }
        await frameGraphBuilder.set(configManager: manager)
        let routes: [(String, () -> Void)] = [
            ("processFrames to the end", { model.processFrames(from: 0) }),
            ("processFrames one frame", { model.processFrames(from: 0, to: 0) }),
            ("processSelectedFrames", { model.processSelectedFrames(with: .none) }),
        ]
        for (name, route) in routes {
            route()
            XCTAssertTrue(model.isProcessingFrames, "\(name) did not start")
            XCTAssertFalse(model.showErrorAlert, name)
            model.stopProcessing()
            await model.pendingStop?.value
            await frameGraphBuilder.cancelAllOperationsAndWait()
        }
    }

    @MainActor
    func testWithNoPainterReProcessThisFrameDeletesAndFindsAgain() async throws {
        let (model, _, directory) = try await threeFrameModel()
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = try await plantFrameFiles(on: model)

        await model.reprocessCurrentFrameFromStart()

        for file in files { XCTAssertFalse(FileManager.default.fileExists(atPath: file), "kept \(file)") }
        XCTAssertNil(model.frames[0].outlierViews, "findOutliersAndRender did not start")
        XCTAssertNotEqual(model.errorMessage, localized("ui.horizon_painter_unsaved_blocks_processing"))
        // let the re-find end before its directory is removed
        let deadline = Date().addingTimeInterval(60)
        while model.frames[0].outlierViews == nil && !model.showErrorAlert && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    @MainActor
    private func putPainterUp(on model: ImageSequenceViewModel) {
        model.horizonPainterMode = .startup
        model.isShowingHorizonPainter = true
    }

    /// A rendered output and an outlier file for frame 0, which is current, and outlier views for it.
    @MainActor
    private func plantFrameFiles(on model: ImageSequenceViewModel) async throws -> [String] {
        model.currentIndex = 0
        model.frames[0].outlierViews = []
        let frame = try XCTUnwrap(model.frames[0].frame)
        let output = try XCTUnwrap(frame.imageAccessor.nameForImage(frameIndex: 0, ofType: .final, atSize: .original))
        let files = [output, await frame.blobBinaryFilename]
        for file in files {
            try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent,
                                                    withIntermediateDirectories: true)
            try Data("x".utf8).write(to: URL(fileURLWithPath: file))
        }
        return files
    }
}

/// #4538: leaving edit mode closes the painter.  Left open behind scrub or grid, every frame change was held back for an alert
/// that only the edit view shows.
final class HorizonPainterModeSwitchTests: XCTestCase {

    @MainActor
    func testLeavingEditModeClosesThePainterAndFramesMoveAgain() async throws {
        for mode in [InteractionMode.scrub, .grid] {
            let (model, _, directory) = try await threeFrameModel()
            defer { try? FileManager.default.removeItem(at: directory) }
            model.interactionMode = .edit
            model.isShowingHorizonPainter = true
            model.horizonPaintingStarted = true
            model.currentIndex = 1
            XCTAssertEqual(model.currentIndex, 0, "a change is held back while painting")
            XCTAssertEqual(model.pendingHorizonFrameChange, 1)

            model.interactionMode = mode

            XCTAssertFalse(model.isShowingHorizonPainter, "\(mode)")
            XCTAssertFalse(model.horizonPaintingStarted, "\(mode)")
            XCTAssertNil(model.pendingHorizonFrameChange, "\(mode)")
            model.currentIndex = 1
            XCTAssertEqual(model.currentIndex, 1, "\(mode)")
        }
    }

    @MainActor
    func testTheStartupPainterStaysAndTurnsTheModePickerOff() async throws {
        let (model, _, directory) = try await threeFrameModel()
        defer { try? FileManager.default.removeItem(at: directory) }
        model.interactionMode = .edit
        XCTAssertFalse(model.modeSwitchingDisabled)
        model.horizonPainterMode = .startup
        model.isShowingHorizonPainter = true
        XCTAssertTrue(model.modeSwitchingDisabled)
        model.interactionMode = .scrub
        XCTAssertTrue(model.isShowingHorizonPainter)
        model.horizonPainterMode = .normal
        XCTAssertFalse(model.modeSwitchingDisabled)
    }

    /// The edit view as `ImageSequenceView` has it: there in edit mode only.
    private struct EditModeOnly: View {
        @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel
        var body: some View {
            if viewModel.interactionMode == .edit {
                FrameEditView()
            } else {
                Color.clear
            }
        }
    }

    /// The painter opens on a saved reference, so it is in refinement with nothing saved by this session: closing it saves.
    @MainActor
    func testSwitchingModeSavesARefinementOnce() async throws {
        let (model, _, directory) = try await threeFrameModel()
        defer { try? FileManager.default.removeItem(at: directory) }
        // the fixture's frames are named without an extension, so give frame 0 the original that name asks for
        let sequence = directory.appendingPathComponent("seq")
        try FileManager.default.copyItem(at: sequence.appendingPathComponent("frame_000.tiff"),
                                         to: sequence.appendingPathComponent("frame_000"))
        let frame = try XCTUnwrap(model.frames[0].frame)
        let width = Int(model.frameWidth)
        let height = Int(model.frameHeight)
        try await frame.saveHorizonReferenceMask(paintedYPerColumn: [Int?](repeating: height / 2, count: width),
                                                 viewWidth: width, viewHeight: height)

        model.currentIndex = 0
        model.interactionMode = .edit
        model.isShowingHorizonPainter = true
        let host = NSHostingView(rootView: EditModeOnly()
                                   .environment(model)
                                   .environment(ViewModel()))
        let window = OffDisplayWindow(contentRect: OffDisplayWindow.farAway, styleMask: [.titled, .closable],
                                      backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        // Never ordered in: SwiftUI runs `onAppear` / `onDisappear` for a view in a window all the same.
        window.alphaValue = 0
        window.contentView = host
        // the reference is read in the background
        for _ in 0..<150 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(model.painterCloseSaveCount, 0)

        model.interactionMode = .scrub
        for _ in 0..<50 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        await model.painterCloseSave?.value

        XCTAssertEqual(model.painterCloseSaveCount, 1)
        XCTAssertFalse(model.showErrorAlert, model.errorMessage)
        OffDisplayWindow.assertNothingShowsOnADisplay()
    }
}
