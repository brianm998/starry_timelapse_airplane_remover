import XCTest
import StarCore
import StarCppBridge
@testable import Star

/// The horizon painter tells the user when detection or a refinement stroke fails, in the
/// desktop client's words, and a failed stroke puts back the horizon the solver last gave.
@MainActor
final class HorizonPaintStateFailureTests: XCTestCase {

    private let bandFailed = "ui.horizon_detection_failed_adjust_the_band_and_try_again"
    private let strokeFailed = "ui.refinement_failed_try_another_stroke"

    private func refinementState() -> HorizonPaintState {
        let state = HorizonPaintState(viewWidth: 100, viewHeight: 100)
        state.loadExistingHorizon([Int?](repeating: 50, count: 100), margin: 10)
        return state
    }

    /// The painter closed with H: nothing of it is left on screen, so the app's alert has to say the save failed.
    func testAFailedSaveOnCloseRaisesTheAppAlert() async throws {
        try XCTSkipIf(getuid() == 0, "root writes into a read-only folder")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("horizon-save-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        var config = Config()
        config.useGPUForMerge = false
        let manager = ConfigManager(configFilename: directory.appendingPathComponent("config.json").path, config: config)
        let model = ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        var pixels = [UInt8](repeating: 255, count: 64)
        let mat = pixels.withUnsafeMutableBytes {
            MatWrapper(width: 8, height: 8,
                       cvType: MatWrapper.cvType(forBitsPerComponent: 8, componentsPerPixel: 1),
                       bytesPerRow: 8, data: $0.baseAddress!, takeOwnership: true)
        }
        let mask = try XCTUnwrap(PixelatedImage(mat: mat))
        let path = directory.appendingPathComponent("reference.tiff").path

        await model.reportingHorizonSaveFailure { try HorizonSaveError.write(mask, to: path) }

        XCTAssertTrue(model.showErrorAlert)
        XCTAssertEqual(model.errorMessage, localized("ui.horizon_save_failed", path))
    }

    func testBandFailureShowsMessage() {
        let state = HorizonPaintState(viewWidth: 100, viewHeight: 100)
        state.setPhase(.computing)
        state.bandComputationFailed()
        XCTAssertEqual(state.detectionError, localized(bandFailed))
        XCTAssertEqual(state.phase, .bandSelection)
    }

    func testRefinementFailureRestoresHorizon() {
        let state = refinementState()
        XCTAssertEqual(state.phase, .refinement)
        state.brushRadius = 20
        state.addStroke(at: CGPoint(x: 50, y: 80))   // paints sky: preview moves down
        XCTAssertNotEqual(state.previewHorizonY?[50], 50)
        state.refinementFailed()
        XCTAssertEqual(state.detectionError, localized(strokeFailed))
        XCTAssertEqual(state.previewHorizonY?[50], 50)
        XCTAssertEqual(state.previewHorizonY ?? [], state.lastHorizonY ?? [nil])
    }

    func testNextStrokeClearsMessage() {
        let state = refinementState()
        state.refinementFailed()
        XCTAssertNotNil(state.detectionError)
        state.addStroke(at: CGPoint(x: 50, y: 50))
        XCTAssertNil(state.detectionError)
    }

    func testEmptyBandIsFailure() {
        XCTAssertFalse(HorizonPaintState.hasDetectedColumn([Int?](repeating: nil, count: 100)))
        XCTAssertFalse(HorizonPaintState.hasDetectedColumn([]))
        XCTAssertTrue(HorizonPaintState.hasDetectedColumn([nil, 3, nil]))
    }
}
