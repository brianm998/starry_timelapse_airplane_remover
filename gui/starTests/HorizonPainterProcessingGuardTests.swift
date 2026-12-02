import XCTest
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
}
