import XCTest
import StarCore
// The app target is named `Star`, not `star` (see `SequenceProgressSettingsWiringTests`).
@testable import Star

/// No single-key hotkey acts while a dialog is up, and all of them work again once the last one closes.
@MainActor
final class DialogHotkeyTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("dialogkeys-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeModel(top: ViewModel? = nil) -> ImageSequenceViewModel {
        var config = Config()
        config.useGPUForMerge = false
        let manager = ConfigManager(configFilename: directory.appendingPathComponent("config.json").path, config: config)
        return ImageSequenceViewModel(viewModel: top, configManager: manager, trashLevel: 0.5, smallTrashMax: 0)
    }

    private func check(_ name: String, _ model: ImageSequenceViewModel,
                       raise: () -> Void, close: () -> Void,
                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(model.menuHotkeysEnabled, "before \(name)", file: file, line: line)
        raise()
        XCTAssertTrue(model.isDialogUp, name, file: file, line: line)
        XCTAssertFalse(model.menuHotkeysEnabled, "under \(name)", file: file, line: line)
        XCTAssertFalse(model.handleTab(), "Tab under \(name)", file: file, line: line)
        close()
        XCTAssertFalse(model.isDialogUp, "after \(name)", file: file, line: line)
        XCTAssertTrue(model.menuHotkeysEnabled, "after \(name)", file: file, line: line)
    }

    private func check(_ name: String, _ model: ImageSequenceViewModel,
                       _ flag: ReferenceWritableKeyPath<ImageSequenceViewModel, Bool>,
                       file: StaticString = #filePath, line: UInt = #line) {
        check(name, model,
              raise: { model[keyPath: flag] = true }, close: { model[keyPath: flag] = false },
              file: file, line: line)
    }

    func testEverySequenceDialogTurnsTheHotkeysOff() {
        let model = makeModel()
        check("startup questions", model, \.shouldShowInitialInstructions)
        check("processing settings", model, \.shouldShowProcessingSettings)
        check("render video", model, \.renderVideoSheetShowing)
        check("pre-processing prompt", model, \.preProcessingRenderPromptShowing)
        check("post-processing prompt", model, \.postProcessingRenderPromptShowing)
        check("multi-select", model, \.multiSelectSheetShowing)
        check("multi-choice", model, \.multiChoiceSheetShowing)
        check("horizon refinement prompt", model, \.showHorizonRefinementPrompt)
        check("tool help", model, \.toolHelpShowing)
        check("change mode", model, \.changeModeShowing)
        check("custom limits", model, \.customLimitsShowing)
        check("error", model, \.showErrorAlert)
        check("change frame", model,
              raise: { model.pendingHorizonFrameChange = 1 }, close: { model.cancelHorizonFrameChange() })
        check("processing screen", model,
              raise: { model.processingModalShowing = true; model.isProcessingFrames = true },
              close: { model.processingModalShowing = false; model.isProcessingFrames = false })
        check("re-open progress", model, \.sequenceProgressModalShowing)
    }

    func testTheHorizonSubmissionQuestionAndDialogTurnTheHotkeysOff() throws {
        var preference = HorizonSubmissionPreference.unset
        let question = HorizonSubmissionQuestion(read: { preference }, write: { preference = $0 })
        let model = makeModel()
        model.horizonSubmissionQuestion = question
        check("horizon submission question", model,
              raise: { question.offer({}) }, close: { question.answer(ask: false) })

        model.set(numberOfFrames: 6)
        model.horizonRelayConfigured = true
        model.horizonUploads = HorizonSubmissionUploads()
        preference = .ask
        model.horizonSubmissionBackend = { NoBackend() }
        check("horizon submission dialog", model,
              raise: {
                  model.recordHorizonSave(frameIndex: 0, line: [10, 10], width: 2, height: 20, automatic: [10, 10])
                  model.offerHorizonSubmission(savedFrameIndex: 0)
              },
              close: { model.horizonSubmission.dialog?.notNow() })
    }

    func testEveryAppDialogReachesTheSequenceThroughTheTopModel() {
        let top = ViewModel()
        let model = makeModel(top: top)
        check("preferences", model,
              raise: { top.showUserPreferencesSheet = true }, close: { top.showUserPreferencesSheet = false })
        check("help request", model,
              raise: { top.openHelpRequest() }, close: { top.helpRequest = nil })
        check("info", model, raise: { top.showInfoDialog = true }, close: { top.showInfoDialog = false })
        check("error", model, raise: { top.showErrorAlert = true }, close: { top.showErrorAlert = false })
        check("close confirmation", model,
              raise: { top.showCloseConfirmation = true }, close: { top.showCloseConfirmation = false })
        check("critical warning", model,
              raise: { top.showWarningAlert = true }, close: { top.showWarningAlert = false })
        let refusal = SequenceInUse(client: .cli, folder: directory.path)
        check("sequence in use", model,
              raise: { top.sequenceInUse = .init(refusal: refusal, retry: {}) }, close: { top.sequenceInUse = nil })
    }

    func testABannerIsNotADialog() {
        let top = ViewModel()
        let model = makeModel(top: top)
        top.report(warning: StarWarning(kind: .memoryPressure, severity: .warning, message: "m"))
        XCTAssertNotNil(top.bannerWarning)
        XCTAssertFalse(model.isDialogUp)
        XCTAssertTrue(model.menuHotkeysEnabled)
    }

    func testThePainterKeepsItsOwnRule() {
        let model = makeModel()
        model.isShowingHorizonPainter = true
        XCTAssertFalse(model.isDialogUp, "the frame keys stay live under it")
        XCTAssertFalse(model.menuHotkeysEnabled)
        XCTAssertTrue(model.handleTab(), "Tab as before")
    }

    // MARK: - the wiring

    private var sources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("star")
    }

    private func source(_ name: String) throws -> String {
        try String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8)
    }

    func testTheKeysOutsideTheMenuFollowTheSameRule() throws {
        XCTAssertTrue(try source("ImageSequenceView.swift").contains(".environment(\\.hotkeysEnabled, !viewModel.isDialogUp)"))
        XCTAssertTrue(try source("ImageSequenceView.swift").contains("TabCatcher { viewModel.handleTab() }"))
        XCTAssertTrue(try source("VideoPlaybackButtons.swift")
                        .contains(".disabled(!hotkeysEnabled || viewModel.isShowingHorizonPainter)"))
        XCTAssertTrue(try source("StarCommands.swift").contains(".disabled(viewModel.isDialogUp)"), "H")
        XCTAssertTrue(try source("ChangeToolButton.swift").contains("viewModel.toolHelpShowing = showing"))
        XCTAssertTrue(try source("RightPanel.swift").contains("viewModel.changeModeShowing = showingChangeMode"))
        XCTAssertTrue(try source("RightPanel.swift").contains("viewModel.customLimitsShowing = showCustom"))
    }

    /// Every `.sheet`, `.alert`, `.popover` and `.confirmationDialog` in the gui, by file, as the line that opens it.  A new one
    /// fails this until it is counted in `isDialogUp` (or `isAppDialogUp`) and listed here, or listed as exempt with its reason.
    private let known: [String: [String]] = [
        // counted
        "ContentView.swift": [
            ".sheet(isPresented: $bindableViewModel.showUserPreferencesSheet) {",
            ".sheet(item: $bindableViewModel.helpRequest) { model in",
            ".sheet(isPresented: Binding(get: { viewModel.horizonSubmissionQuestion.isShowing }, set: { _ in })) {",
            ".alert(viewModel.warningTitle, isPresented: $bindableViewModel.showSystemWarningAlert) {",
            ".alert(localized(\"ui.sequence_in_use_title\"),",
            ".sheet(isPresented: $bindableViewModel.showStoppedRunSheet) {",
        ],
        "ImageSequenceView.swift": [
            ".sheet(isPresented: $viewModel.multiChoiceSheetShowing) {",
            ".sheet(isPresented: $viewModel.multiSelectSheetShowing) {",
            ".sheet(isPresented: $viewModel.renderVideoSheetShowing) {",
            ".sheet(isPresented: $viewModel.preProcessingRenderPromptShowing) {",
            ".sheet(isPresented: $viewModel.postProcessingRenderPromptShowing) {",
            ".sheet(isPresented: $viewModel.shouldShowProcessingSettings) {",
            ".sheet(isPresented: Binding(",     // the startup questions
            ".alert(localized(\"ui.error\"), isPresented: $viewModel.showErrorAlert) {",
            ".sheet(item: Binding(get: { viewModel.horizonSubmission.dialog }, set: { _ in })) { dialog in",
            ".alert(localized(\"ui.horizon_refinement_prompt_title\"),",
        ],
        "FrameEditView.swift": [".alert(localized(\"ui.horizon_change_frame.title\"),"],
        "ChangeToolButton.swift": [".sheet(isPresented: $showing) {"],
        "RightPanel.swift": [
            ".sheet(isPresented: $showingChangeMode) {",
            ".popover(isPresented: $showCustom, content: customLimits)",
        ],
        // exempt: nested in the startup questions, processing settings and submission dialog, all counted
        "StartupView.swift": [".sheet(isPresented: $showSpeedSheet) {"],
        "ProcessingSettingsView.swift": [".alert(localized(\"ui.reprocess_already_processed_frames_question\"),"],
        "HorizonSubmissionPromptView.swift": [
            ".alert(localized(\"ui.horizon_submission.precision_needed.title\"), isPresented: $model.askingPrecision) {",
        ],
        // exempt: the start screen's, where there is no sequence and no hotkey
        "InitialView.swift": [
            ".sheet(item: $viewModel.pendingVideoImport) { pending in",
            ".sheet(item: $viewModel.pendingSequenceOpen) { pending in",
            ".sheet(item: $viewModel.downloadVideoModel) { model in",
            ".sheet(isPresented: $viewModel.newReleaseSheetShowing) {",
        ],
        // exempt: a secondary window's
        "AlignmentWindowView.swift": [".sheet(isPresented: $showingInfo) {"],
    ]

    func testEveryPresentationIsKnown() throws {
        let pattern = try NSRegularExpression(pattern: #"\.(sheet|alert|popover|confirmationDialog)\("#)
        var found: [String: [String]] = [:]
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            for line in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n") {
                let text = line.trimmingCharacters(in: .whitespaces)
                guard !text.hasPrefix("//"),
                      pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil else { continue }
                found[file.lastPathComponent, default: []].append(text)
            }
        }
        for name in Set(found.keys).union(known.keys).sorted() {
            XCTAssertEqual((found[name] ?? []).sorted(), (known[name] ?? []).sorted(), name)
        }
    }
}

/// A dialog needs somewhere to send; nothing is sent from these tests.
private struct NoBackend: HorizonSubmissionBackend {
    func estimate(_ options: HorizonSubmissionOptions) async throws -> HorizonSubmissionEstimate {
        throw CancellationError()
    }
    func start(_ options: HorizonSubmissionOptions) async throws -> String { throw CancellationError() }
    func updates(_ uploadID: String) async -> AsyncStream<HorizonUploadStatus>? { nil }
}
