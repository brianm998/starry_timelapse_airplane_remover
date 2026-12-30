import XCTest
import SwiftUI
import StarCore
@testable import Star

/// #4562: small differences between the two clients, on the gui's side.
@MainActor
final class SmallClientDifferencesTests: XCTestCase {

    private func source(_ name: String) throws -> String {
        try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                     .appendingPathComponent("star/\(name)"), encoding: .utf8)
    }

    /// The text from `start` to the next `end`.
    private func block(_ text: String, from start: String, to end: String) throws -> String {
        let from = try XCTUnwrap(text.range(of: start), start)
        let to = try XCTUnwrap(text.range(of: end, range: from.upperBound..<text.endIndex), end)
        return String(text[from.lowerBound..<to.lowerBound])
    }

    /// 1: a failed first fit goes back to band selection, so that toolbar has to say why.
    func testTheBandSelectionToolbarShowsTheFailure() throws {
        let painter = try source("HorizonPainterView.swift")
        let toolbar = try block(painter, from: "private var bandSelectionToolbar", to: "// MARK: Computing toolbar")
        XCTAssertTrue(toolbar.contains("failureLabel"))
        XCTAssertTrue(try block(painter, from: "private var failureLabel", to: "// MARK:").contains("paintState.detectionError"))
    }

    /// 2
    func testTheStartupPainterHasNoApplyToNearbySwitch() throws {
        XCTAssertFalse(HorizonPainterToolbarView.showsApplyToNearbyFrames(mode: .startup))
        XCTAssertTrue(HorizonPainterToolbarView.showsApplyToNearbyFrames(mode: .normal))
        XCTAssertTrue(try source("HorizonPainterView.swift")
                        .contains("if Self.showsApplyToNearbyFrames(mode: viewModel.horizonPainterMode) {"))
    }

    /// 3: the save made by closing the painter counts the frame as a reference, as the Save button's does.
    func testASaveOnCloseRecordsTheUserHorizon() async throws {
        let (model, _, directory) = try await threeFrameModel()
        defer { try? FileManager.default.removeItem(at: directory) }
        // the fixture's frames are named without an extension, so give frame 1 the original that name asks for
        let sequence = directory.appendingPathComponent("seq")
        try FileManager.default.copyItem(at: sequence.appendingPathComponent("frame_001.tiff"),
                                         to: sequence.appendingPathComponent("frame_001"))
        let frame = try XCTUnwrap(model.frames[1].frame)
        let width = Int(model.frameWidth)
        let height = Int(model.frameHeight)
        XCTAssertFalse(model.frames[1].existingImages.contains(.userHorizon))
        model.saveHorizonOnPainterClose(frame: frame, paintedY: [Int?](repeating: height / 2, count: width),
                                        width: width, height: height, interaction: nil)
        await model.painterCloseSave?.value
        XCTAssertFalse(model.showErrorAlert, model.errorMessage)
        XCTAssertTrue(model.frames[1].existingImages.contains(.userHorizon))
    }

    /// 4: never set means on, as the painter reads it.
    func testTheInstructionsSwitchReadsOnWhenNeverSet() throws {
        let content = try source("ContentView.swift")
        XCTAssertTrue(content.contains("get: { viewModel.userPreferences.showHorizonPainterInstructions ?? true },"))
    }

    /// 5
    func testAnotherVersionRaisesADismissableBanner() async throws {
        let (model, _, directory) = try await threeFrameModel { $0.starVersion = "0.0.1" }
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertEqual(model.versionWarning,
                       localized("ui.sequence_processed_with_other_version", "0.0.1", Config.latestVersion))
        XCTAssertNil(ImageSequenceViewModel.versionMismatchWarning(sessionVersion: Config.latestVersion))
        XCTAssertNil(ImageSequenceViewModel.versionMismatchWarning(sessionVersion: ""))
        XCTAssertTrue(try source("ContentView.swift").contains("VersionWarningBannerView(message: message) { sequence.versionWarning = nil }"))
    }

    func testTheSameVersionRaisesNone() async throws {
        let (model, _, directory) = try await threeFrameModel()
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertNil(model.versionWarning)
    }

    /// 8: every apply button is the default one, every Cancel answers Esc, and a negative count turns the apply off.
    func testTheMultiFrameSheetsHaveReturnAndEsc() throws {
        for (file, variable, buttons) in [("MultiChoiceSheetView.swift", "multiChoiceType", 10),
                                          ("MultiSelectSheetView.swift", "multiSelectionType", 5)] {
            let text = try source(file)
            XCTAssertEqual(text.components(separatedBy: ".keyboardShortcut(.defaultAction)").count - 1, buttons, file)
            XCTAssertEqual(text.components(separatedBy: ".disabled(\(variable).refusesCount(number_of_frames))").count - 1,
                           buttons, file)
            XCTAssertEqual(text.components(separatedBy: ".keyboardShortcut(.cancelAction)").count - 1, 1, file)
        }
    }

    func testOnlyANegativeCountOfACountedRangeIsRefused() {
        XCTAssertTrue(MultiSelectionType.someAfter.refusesCount(-1))
        XCTAssertTrue(MultiSelectionType.someBefore.refusesCount(-5))
        XCTAssertFalse(MultiSelectionType.someAfter.refusesCount(0))
        XCTAssertFalse(MultiSelectionType.all.refusesCount(-1))
    }

    /// 12: an edge arrow goes through the group's own click, so the chosen tool is used.
    func testAnArrowClickIsAGroupClick() throws {
        let view = try source("OutlierGroupView.swift")
        let arrow = try block(view, from: "private func arrowImage", to: "static let frameLinesTakeHits")
        XCTAssertTrue(arrow.contains("tapGroup()"))
        XCTAssertFalse(arrow.contains("toggleRemoveReason"))
        XCTAssertTrue(view.contains(".onTapGesture { tapGroup() }"))
    }
}
