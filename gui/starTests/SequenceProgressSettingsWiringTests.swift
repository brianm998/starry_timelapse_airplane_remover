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

    /// The sheet is attached inside `BottomRightView`'s edit-mode branch and a re-opened
    /// sequence is in `.scrub`, so raising the flag without entering edit mode shows nothing.
    func testSettingsClosesThePanelEntersEditModeAndRaisesTheSettingsSheet() throws {
        let model = try source("ImageSequenceViewModel.swift")
        let start = try XCTUnwrap(model.range(of: "func openSettingsForOpenedSequence()"))
        let end = try XCTUnwrap(model.range(of: "}", range: start.upperBound..<model.endIndex))
        let body = String(model[start.upperBound..<end.lowerBound])

        let close = try XCTUnwrap(body.range(of: "sequenceProgressModalShowing = false"))
        let edit = try XCTUnwrap(body.range(of: "enterEditMode()"))
        let sheet = try XCTUnwrap(body.range(of: "shouldShowProcessingSettings = true"))
        XCTAssertLessThan(close.lowerBound, edit.lowerBound)
        XCTAssertLessThan(edit.lowerBound, sheet.lowerBound,
                          "the flag set before edit mode is set from .scrub, where no sheet is attached")

        XCTAssertTrue(try source("SequenceProgressView.swift")
                        .contains("openSettings: { viewModel.openSettingsForOpenedSequence() }"))
        XCTAssertTrue(try source("BottomRightView.swift")
                        .contains("$viewModel.shouldShowProcessingSettings"))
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
        XCTAssertEqual(model.interactionMode, .edit, "the sheet is attached in edit mode only")
        XCTAssertTrue(model.processingModalShowing)

        // what the sheet's Dismiss does
        model.shouldShowProcessingSettings = false

        XCTAssertTrue(model.isProcessingFrames)
        XCTAssertTrue(model.isProcessingModalUp)
        model.isProcessingFrames = false
    }
}
