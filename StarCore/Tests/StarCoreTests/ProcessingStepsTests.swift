import XCTest
@testable import StarCore

/// The alignment validation row: listed between the alignment and what uses it, and moving
/// frame by frame while its one operation runs.
final class ProcessingStepsTests: XCTestCase {

    private func types(moving: Bool, earth: Bool) -> [OperationType] {
        ProcessingSteps.types(horizonDetectionEnabled: true,
                              hasStaticReferenceHorizon: false,
                              cameraWasMoving: moving,
                              allowEarthAlignment: earth,
                              usesOutliers: true)
    }

    func testStaticAndMovingConfigsListAlignmentValidationAfterTheAlignment() throws {
        let staticTypes = types(moving: false, earth: false)
        let validation = try XCTUnwrap(staticTypes.firstIndex(of: .alignmentValidation))
        XCTAssertEqual(staticTypes[validation - 1], .starHomography)
        XCTAssertEqual(staticTypes[validation + 1], .outliers)

        let movingTypes = types(moving: true, earth: true)
        let movingValidation = try XCTUnwrap(movingTypes.firstIndex(of: .alignmentValidation))
        XCTAssertEqual(movingTypes[movingValidation - 1], .earthHomography)
        XCTAssertLessThan(movingValidation, try XCTUnwrap(movingTypes.firstIndex(of: .merge)))
    }

    func testRowHasNameHelpAndNeeds() {
        XCTAssertFalse(OperationType.alignmentValidation.stepName.hasPrefix("ui."))
        XCTAssertNotEqual(OperationType.alignmentValidation.stepName, "alignmentValidation")
        XCTAssertFalse(OperationType.alignmentValidation.stepHelp.isEmpty)
        XCTAssertFalse(OperationType.alignmentValidation.stepNeeds.isEmpty)
        XCTAssertFalse(OperationType.alignmentValidation.stepActivity.isEmpty)
        XCTAssertFalse(OperationType.alignmentValidation.stepBrief.isEmpty)
    }

    func testProgressAdvancesByUnitsWhileTheOpRuns() throws {
        let counts: [OperationType: [OperationState: UInt]] = [.alignmentValidation: [.running: 1]]
        func row(done: Int) throws -> ProcessingStepProgress {
            try XCTUnwrap(ProcessingSteps.progress(
              for: [.alignmentValidation], counts: counts,
              units: [.alignmentValidation: .init(done: done, total: 10)]).first)
        }
        let start = try row(done: 0)
        XCTAssertEqual(start.total, 10)
        XCTAssertEqual(start.running, 1)
        XCTAssertEqual(start.completed, 0)
        let mid = try row(done: 4)
        XCTAssertEqual(mid.completed, 4)
        XCTAssertEqual(mid.total, 10)

        let finished = try XCTUnwrap(ProcessingSteps.progress(
          for: [.alignmentValidation], counts: [.alignmentValidation: [.done: 1]],
          units: [.alignmentValidation: .init(done: 4, total: 10)]).first)
        XCTAssertEqual(finished.completed, 10)
        XCTAssertEqual(finished.queued + finished.running, 0)
    }

    func testProgressWithoutUnitsFallsBackToOperationCounts() throws {
        let row = try XCTUnwrap(ProcessingSteps.progress(
          for: [.alignmentValidation], counts: [.alignmentValidation: [.queued: 1]]).first)
        XCTAssertEqual(row.total, 1)
    }

    func testTheOpCountsEachFrameItValidates() async throws {
        let harness = try await FrameHarness.make(frameCount: 3, named: "validation-progress")
        defer { harness.cleanUp() }
        await harness.updateConfig { $0.useGPUForMerge = false }
        let op = AlignmentValidationOp(
          frames: harness.frames,
          configManager: harness.configManager,
          errorClosure: { _ in },
          abortClosure: { _ in })
        // the totals arrive through the main actor
        for _ in 0..<100 {
            if await Self.units().total == 3 { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let total = await Self.units().total
        XCTAssertEqual(total, 3)
        await op.asyncExecute()
        for _ in 0..<100 {
            if await Self.units().done == 3 { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let done = await Self.units().done
        XCTAssertEqual(done, 3)
    }

    @MainActor
    private static func units() -> (total: Int?, done: Int?) {
        let u = frameGraphViewModel.units[.alignmentValidation]
        return (u?.total, u?.done)
    }
}
