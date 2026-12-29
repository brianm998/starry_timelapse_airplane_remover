import XCTest
import AVFoundation
import SwiftUI
import Observation
import StarCore
import StarCppBridge
// The app target is named `Star`, not `star` — the lowercase name belongs to the .xcodeproj
// and to this test target.  TEST_HOST points at Star.app, so this is what links.
@testable import Star


final class SequenceProgressSettingsWiringTests: XCTestCase {
    private func source(_ name: String) throws -> String {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: dir.appendingPathComponent("star/\(name)"), encoding: .utf8)
    }

    /// A re-opened sequence is in `.scrub`; asking for the settings lands the user in edit mode.
    func testSettingsClosesThePanelEntersEditModeAndRaisesTheSettingsSheet() throws {
        let model = try source("ImageSequenceViewModel.swift")
        let start = try XCTUnwrap(model.range(of: "func openSettingsForOpenedSequence()"))
        let end = try XCTUnwrap(model.range(of: "}", range: start.upperBound..<model.endIndex))
        let body = String(model[start.upperBound..<end.lowerBound])

        let close = try XCTUnwrap(body.range(of: "sequenceProgressModalShowing = false"))
        let edit = try XCTUnwrap(body.range(of: "enterEditMode()"))
        let sheet = try XCTUnwrap(body.range(of: "shouldShowProcessingSettings = true"))
        XCTAssertLessThan(close.lowerBound, edit.lowerBound)
        XCTAssertLessThan(edit.lowerBound, sheet.lowerBound)

        XCTAssertTrue(try source("SequenceProgressView.swift")
                        .contains("openSettings: { viewModel.openSettingsForOpenedSequence() }"))
    }

    /// A sheet inside a mode's branch closes with the mode, and cannot be raised from another one.
    func testTheSequenceSheetsAreAttachedInEveryMode() throws {
        let bar = try source("BottomRightView.swift")
        let view = try source("ImageSequenceView.swift")
        let modifier = try XCTUnwrap(view.range(of: "private struct SequenceSheets: ViewModifier {"))
        let sheets = String(view[modifier.upperBound...])

        for flag in ["$viewModel.multiChoiceSheetShowing", "$viewModel.multiSelectSheetShowing",
                     "$viewModel.renderVideoSheetShowing", "$viewModel.preProcessingRenderPromptShowing",
                     "$viewModel.postProcessingRenderPromptShowing", "$viewModel.shouldShowProcessingSettings",
                     "get: { viewModel.presentsInitialInstructions }"] {
            XCTAssertTrue(sheets.contains(flag), "\(flag) is not attached in SequenceSheets")
            XCTAssertFalse(bar.contains(".sheet(isPresented: \(flag)"), "\(flag) is attached in BottomRightView")
        }
        XCTAssertFalse(bar.contains(".sheet("), "BottomRightView is inside the edit-mode branch")
        XCTAssertFalse(sheets.contains("interactionMode"), "no sheet depends on the mode")

        // applied to the whole view, after the mode branches have closed, and inside the hotkey environment
        let applied = try XCTUnwrap(view.range(of: ".modifier(SequenceSheets(viewModel: viewModel))"))
        let tabCatcher = try XCTUnwrap(view.range(of: "TabCatcher {"))
        let hotkeys = try XCTUnwrap(view.range(of: ".environment(\\.hotkeysEnabled"))
        XCTAssertLessThan(tabCatcher.upperBound, applied.lowerBound)
        XCTAssertLessThan(applied.upperBound, hotkeys.lowerBound)
    }
}

/// The processing dialog's gear, right of Preview, opens the settings and leaves the dialog up behind them.
final class ProcessingModalSettingsGearTests: XCTestCase {
    private func source(_ name: String) throws -> String {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: dir.appendingPathComponent("star/\(name)"), encoding: .utf8)
    }

    func testTheGearFollowsPreviewAndOpensTheSettings() throws {
        let src = try source("ProcessingModalView.swift")
        let footer = try XCTUnwrap(src.components(separatedBy: "private var footer: some View {").last)
        let preview = try XCTUnwrap(footer.range(of: "Button(localized(\"ui.preview\"), action: dismiss)"))
        let gear = try XCTUnwrap(footer.range(of: "Button(action: openSettings)"))
        XCTAssertLessThan(preview.upperBound, gear.lowerBound)
        let button = String(footer[gear.lowerBound...])
        XCTAssertTrue(button.contains("Text(\"⚙\")"))
        XCTAssertTrue(button.contains(".help(localized(\"ui.processing_settings\"))"))
        XCTAssertTrue(button.contains(".accessibilityIdentifier(\"processing.settings\")"))
        XCTAssertTrue(src.contains("openSettings: { viewModel.openSettingsFromProcessingModal() }"))
    }

    @MainActor
    func testClosingTheSettingsReturnsToTheProcessingDialogWhileTheRunGoesOn() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gear-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var config = Config()
        config.useGPUForMerge = false
        let manager = ConfigManager(configFilename: directory.appendingPathComponent("config.json").path, config: config)
        let model = ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        model.isProcessingFrames = true
        model.processingModalShowing = true

        model.openSettingsFromProcessingModal()

        XCTAssertTrue(model.shouldShowProcessingSettings)
        XCTAssertEqual(model.interactionMode, .edit)
        XCTAssertTrue(model.processingModalShowing)

        // what the sheet's Dismiss does
        model.shouldShowProcessingSettings = false

        XCTAssertTrue(model.isProcessingFrames)
        XCTAssertTrue(model.isProcessingModalUp)
        model.isProcessingFrames = false
    }
}
