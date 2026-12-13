import XCTest
import AVFoundation
import SwiftUI
import Observation
import StarCore
import StarCppBridge
// The app target is named `Star`, not `star` — the lowercase name belongs to the .xcodeproj
// and to this test target.  TEST_HOST points at Star.app, so this is what links.
@testable import Star


/// The pre-processing "Render video after processing?" prompt: Yes leads to the render options, "Use These Settings" starts processing with
/// auto-render on and the whole choice (resolution included) goes on to the automatic render, Cancel goes back to the question.
/// The flow is tested on its own, and what the answers write into the sequence's config through a view model with no frames.
final class PreProcessingRenderFlowTests: XCTestCase {

    private let chosen = RenderChoice(frameRate: .custom(29.97),
                                      codec: .prores,
                                      encoder: .prores,
                                      pixelFormat: .yuv444p10le,
                                      muxer: .mov,
                                      resolution: .p1080)

    func testYesThenConfirmStartsWithAutoRenderAndCarriesTheChoice() {
        var flow = PreProcessingRenderFlow()
        flow.open()
        XCTAssertEqual(flow.step, .asking)

        flow.yes()
        XCTAssertEqual(flow.step, .choosingOptions, "Yes asks how to render; it starts nothing")
        XCTAssertNil(flow.choice)

        let start = flow.confirm(chosen)
        XCTAssertEqual(start, .init(autoRender: true, dontAskAgain: false))
        XCTAssertEqual(flow.step, .closed)
        XCTAssertEqual(flow.choice, chosen)
        XCTAssertEqual(flow.choice?.resolution, .p1080, "the resolution is not a preference: it has to travel with the choice")
    }

    func testTheConfirmedChoiceIsHandedToTheAutoRenderOnce() {
        var flow = PreProcessingRenderFlow()
        flow.open()
        flow.yes()
        _ = flow.confirm(chosen)

        XCTAssertEqual(flow.takeChoice(), chosen)
        XCTAssertNil(flow.takeChoice(), "the post-processing prompt's Yes must not reuse it")

        // a choice left from an earlier question is not the answer to a new one
        flow.open()
        flow.yes()
        _ = flow.confirm(chosen)
        flow.open()
        XCTAssertNil(flow.choice)
    }

    func testCancelInTheOptionsReturnsToThePromptWithoutStarting() {
        var flow = PreProcessingRenderFlow()
        flow.open()
        flow.yes()
        flow.cancelOptions()
        XCTAssertEqual(flow.step, .asking)
        XCTAssertNil(flow.choice)
        XCTAssertNil(flow.confirm(chosen), "the options are not showing, so there is nothing to confirm")
        XCTAssertEqual(flow.step, .asking)

        flow.yes()
        XCTAssertEqual(flow.step, .choosingOptions, "Yes again goes on to the options")
    }

    func testNoAndDontAskAgainStartAsBefore() {
        var flow = PreProcessingRenderFlow()
        flow.open()
        XCTAssertEqual(flow.no(), .init(autoRender: false, dontAskAgain: false))
        XCTAssertEqual(flow.step, .closed)

        flow.open()
        XCTAssertEqual(flow.dontAskAgain(), .init(autoRender: false, dontAskAgain: true))
        XCTAssertEqual(flow.step, .closed)

        // neither keeps a choice
        flow.open()
        flow.yes()
        _ = flow.confirm(chosen)
        _ = flow.no()
        XCTAssertNil(flow.takeChoice())
    }

    @MainActor
    private func model() throws -> (ImageSequenceViewModel, ConfigManager, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("render-answer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var config = Config()
        config.useGPUForMerge = false
        let manager = ConfigManager(configFilename: directory.appendingPathComponent("config.json").path, config: config)
        let model = ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        return (model, manager, directory)
    }

    @MainActor
    func testConfirmingTheOptionsWritesTheAnswerAndEverySettingIntoTheConfig() async throws {
        let (model, manager, directory) = try model()
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertNil(manager.config().renderVideoAfterProcessing)

        model.preProcessingFlow.open()
        model.chooseRenderOptions()
        model.confirmRenderOptions(chosen)

        try? await manager.flush()
        let saved = try Config.read(fromJsonFilename: manager.jsonFilename())
        XCTAssertEqual(saved.renderVideoAfterProcessing, true)
        XCTAssertEqual(saved.frameRate, chosen.frameRate)
        XCTAssertEqual(saved.codec, chosen.codec)
        XCTAssertEqual(saved.encoder, chosen.encoder)
        XCTAssertEqual(saved.pixelFormat, chosen.pixelFormat)
        XCTAssertEqual(saved.muxer, chosen.muxer)
        XCTAssertEqual(saved.outputResolution, .p1080)
        XCTAssertEqual(model.renderVideoAfterProcessing, true)
        XCTAssertEqual(model.initialRenderChoice.resolution, .p1080, "the options start from what was chosen last time")
    }

    @MainActor
    func testAnsweringNoWritesFalseAndLeavesTheSettings() async throws {
        let (model, manager, directory) = try model()
        defer { try? FileManager.default.removeItem(at: directory) }
        let before = manager.config()

        model.preProcessingFlow.open()
        model.confirmStartProcessing(autoRender: false, dontAskAgain: false)

        try? await manager.flush()
        let saved = try Config.read(fromJsonFilename: manager.jsonFilename())
        XCTAssertEqual(saved.renderVideoAfterProcessing, false)
        XCTAssertEqual(saved.codec, before.codec)
        XCTAssertEqual(saved.outputResolution, before.outputResolution)
    }

    @MainActor
    func testRenderSettingsAreRecordedWithoutAnsweringTheQuestion() throws {
        let (model, manager, directory) = try model()
        defer { try? FileManager.default.removeItem(at: directory) }

        model.recordRenderSettings(chosen)

        XCTAssertNil(manager.config().renderVideoAfterProcessing)
        XCTAssertEqual(manager.config().outputResolution, .p1080)
        XCTAssertEqual(manager.config().pixelFormat, chosen.pixelFormat)
    }

    // MARK: - the re-open panel's checkbox

    func testHowAReopenedRunEndsFollowsTheStoredAnswer() {
        XCTAssertEqual(ReopenedRunEnd.of(answer: true, skipRenderPrompts: false), .render)
        XCTAssertEqual(ReopenedRunEnd.of(answer: true, skipRenderPrompts: true), .render, "a yes is not a prompt")
        XCTAssertEqual(ReopenedRunEnd.of(answer: false, skipRenderPrompts: false), .nothing)
        XCTAssertEqual(ReopenedRunEnd.of(answer: false, skipRenderPrompts: true), .nothing)
        XCTAssertEqual(ReopenedRunEnd.of(answer: nil, skipRenderPrompts: false), .ask)
        XCTAssertEqual(ReopenedRunEnd.of(answer: nil, skipRenderPrompts: true), .nothing)
    }

    /// A model of a sequence re-opened from a config holding `answer` and the `chosen` video settings.
    @MainActor
    private func reopened(answer: Bool?) throws -> (ImageSequenceViewModel, ConfigManager, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("reopen-render-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var config = Config()
        config.useGPUForMerge = false
        config.renderVideoAfterProcessing = answer
        chosen.write(into: &config)
        let manager = ConfigManager(configFilename: directory.appendingPathComponent("config.json").path, config: config)
        let model = ImageSequenceViewModel(viewModel: nil, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
        model.sequenceProgressModalShowing = true
        return (model, manager, directory)
    }

    @MainActor
    func testFinishingWithTheBoxTickedAsksNothingAndRendersWithTheStoredSettings() throws {
        let (model, _, directory) = try reopened(answer: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertEqual(model.renderVideoAfterProcessing, true, "the box opens ticked")

        model.finishProcessingOpenedSequence()

        XCTAssertFalse(model.sequenceProgressModalShowing)
        XCTAssertFalse(model.preProcessingRenderPromptShowing, "the question was answered already")
        XCTAssertEqual(model.preProcessingFlow.step, .closed)
        XCTAssertTrue(model.isProcessingFrames)

        model.handleProcessingDone()

        XCTAssertTrue(model.renderVideoSheetShowing)
        XCTAssertTrue(model.renderVideoAutoStart)
        XCTAssertEqual(model.renderVideoAutoChoice, model.initialRenderChoice)
        XCTAssertEqual(model.renderVideoAutoChoice?.resolution, .p1080)
        XCTAssertFalse(model.postProcessingRenderPromptShowing)
    }

    @MainActor
    func testFinishingWithAStoredNoAsksNothingBeforeOrAfter() throws {
        let (model, _, directory) = try reopened(answer: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        model.finishProcessingOpenedSequence()
        XCTAssertFalse(model.preProcessingRenderPromptShowing)
        XCTAssertTrue(model.isProcessingFrames)
        model.handleProcessingDone()

        XCTAssertFalse(model.postProcessingRenderPromptShowing)
        XCTAssertFalse(model.renderVideoSheetShowing)
    }

    @MainActor
    func testFinishingNeverAnsweredAsksOnlyAtTheEnd() throws {
        let (model, manager, directory) = try reopened(answer: nil)
        defer { try? FileManager.default.removeItem(at: directory) }

        model.finishProcessingOpenedSequence()
        XCTAssertFalse(model.preProcessingRenderPromptShowing)
        XCTAssertTrue(model.isProcessingFrames)
        model.handleProcessingDone()

        // the preference is this machine's own, which a test must not write
        let skip = model.userPreferences.skipRenderPromptAfterProcessing == true
        XCTAssertEqual(model.postProcessingRenderPromptShowing, !skip)
        XCTAssertFalse(model.renderVideoSheetShowing)
        XCTAssertNil(manager.config().renderVideoAfterProcessing, "finishing is not an answer")
    }

    @MainActor
    func testTogglingTheBoxWritesTheConfigAndLeavesTheSettings() async throws {
        let (model, manager, directory) = try reopened(answer: nil)
        defer { try? FileManager.default.removeItem(at: directory) }

        model.setRenderVideoWhenProcessingFinishes(true)
        XCTAssertEqual(model.renderVideoAfterProcessing, true)
        XCTAssertEqual(manager.config().renderVideoAfterProcessing, true)

        model.setRenderVideoWhenProcessingFinishes(false)
        try? await manager.flush()
        let saved = try Config.read(fromJsonFilename: manager.jsonFilename())
        XCTAssertEqual(saved.renderVideoAfterProcessing, false)
        XCTAssertEqual(saved.codec, chosen.codec)
        XCTAssertEqual(saved.outputResolution, .p1080)

        model.finishProcessingOpenedSequence()
        model.handleProcessingDone()
        XCTAssertFalse(model.postProcessingRenderPromptShowing, "unticked is a no")
        XCTAssertFalse(model.renderVideoSheetShowing)
    }

    func testTheViewModelActsOnTheFlow() throws {
        let model = try source("ImageSequenceViewModel.swift")
        XCTAssertTrue(model.contains("preProcessingFlow.yes()"))
        XCTAssertTrue(model.contains("renderVideoAutoChoice = preProcessingFlow.takeChoice()"), "the choice reaches the automatic render")
        XCTAssertTrue(model.contains("confirmStartProcessing(autoRender: start.autoRender, dontAskAgain: start.dontAskAgain)"))
        let prompt = try source("PreProcessingRenderPromptView.swift")
        XCTAssertTrue(prompt.contains("viewModel.chooseRenderOptions()"), "Yes no longer starts processing itself")
        XCTAssertTrue(prompt.contains("prompt.pre.yes") && prompt.contains("prompt.pre.no"))
        XCTAssertTrue(prompt.contains("prompt.options.confirm"))
        let sheet = try source("RenderVideoSheetView.swift")
        XCTAssertTrue(sheet.contains("autoChoice: RenderChoice?"), "the automatic render's sheet starts from the choice")
        XCTAssertTrue(sheet.contains("viewModel.recordRenderSettings(draft.choice)"), "a render from the sheet records its settings")
    }

    private func source(_ relativePath: String) throws -> String {
        let guiDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: guiDir.appendingPathComponent("star/\(relativePath)"), encoding: .utf8)
    }
}
