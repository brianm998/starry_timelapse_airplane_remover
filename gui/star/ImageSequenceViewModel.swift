import Foundation
import SwiftUI
import Cocoa
import StarCore
import Semaphore
import logging
import StarCppBridge

public enum VideoPlayMode: String, Equatable, CaseIterable {
    case forward
    case reverse
}

enum HorizonPainterMode: Sendable {
    case normal
    case startup
}

public enum ToolType: String, Equatable, CaseIterable {
    case remove
    case keep
    case razor
    case shovel
    case trash
    case removeFromTrash
    case multi
    case information
    case none
    
    var localizedName: String {
        displayName
    }

    public static var allCases: [ToolType] {
        [
          .remove,
          .keep,
          .razor,
          .shovel,
          .trash,
          .removeFromTrash,
          .multi,
          .information
        ]
    }
    
    var iconName: String {
        switch self {
        case .remove:
            return "remove_icon"
        case .keep:
            return "keep_icon"
        case .razor:
            return "razor_icon"
        case .shovel:
            return "shovel_icon"
        case .trash:
            return "add_to_trash_icon"
        case .removeFromTrash:
            return "remove_from_trash_icon"
        case .multi:
            return "multi_choice_icon"
        case .information:
            return "info_icon"
        case .none:
            return "shovel_icon"
        }
    }

    /// Hover text for this tool, shown on its row in the right panel.
    var helpText: String {
        localized("tool.help.\(rawValue)")
    }

    var displayName: String {
        switch self {
        case .remove:
            return localized("tool.remove")
        case .keep:
            return localized("tool.keep")
        case .razor:
            return localized("tool.razor")
        case .shovel:
            return localized("tool.shovel")
        case .trash:
            return localized("tool.trash")
        case .removeFromTrash:
            return localized("tool.removeFromTrash")
        case .multi:
            return localized("tool.multi")
        case .information:
            return localized("tool.information")
        case .none:
            return localized("tool.none")
        }
    }
}

public enum InteractionMode: String, Equatable, CaseIterable {
    case edit
    case scrub
    case grid

    var localizedName: String {
        switch self {
        case .edit: localized("interaction_mode.edit")
        case .scrub: localized("interaction_mode.scrub")
        case .grid: localized("interaction_mode.grid")
        }
    }
}

// view model for a sequence of images
@MainActor @Observable
public final class ImageSequenceViewModel {
    let config: ConfigManager

    /// A view onto the one live copy, not a copy of it — see `UserPreferencesStore`.
    var userPreferences: UserPreferences {
        get { UserPreferencesStore.shared.preferences }
        set {
            UserPreferencesStore.shared.preferences = newValue
            applyUserPreferences()
        }
    }

    /// Seed the video settings this view model works from with whatever the preferences hold.
    ///
    /// Called on every write through `userPreferences` — which is what the `didSet` on the
    /// old stored property did — and by `ViewModel` on a freshly opened sequence, whose
    /// settings start at their defaults until this runs.
    func applyUserPreferences() {
        if let frameRate = userPreferences.frameRate {
            self.frameRate = frameRate
        }
        if let codec = userPreferences.codec {
            self.codec = codec
        }
        if let encoder = userPreferences.encoder {
            self.encoder = encoder
        }
        if let pixelFormat = userPreferences.pixelFormat {
            self.pixelFormat = pixelFormat
        }
        if let muxer = userPreferences.muxer {
            self.muxer = muxer
        }
        // The GPU toggles belong to the machine, not to a sequence, so what the user chose
        // wins over whatever the sequence's own config.json was last saved with.  Compared
        // first so seeding what already matches does not rewrite the config.
        if let useGPUForMerge = userPreferences.useGPUForMerge, useGPUForMerge != self.useGPUForMerge {
            self.useGPUForMerge = useGPUForMerge
        }
        if let useGPUForSIFT = userPreferences.useGPUForSIFT, useGPUForSIFT != self.useGPUForSIFT {
            self.useGPUForSIFT = useGPUForSIFT
        }
        if let useGPUForAKAZE = userPreferences.useGPUForAKAZE, useGPUForAKAZE != self.useGPUForAKAZE {
            self.useGPUForAKAZE = useGPUForAKAZE
        }
    }

    // how far zoomed in the edit view is.
    // 1 is pixel to pixel, less than one is smaller.
    var currentZoomScale: CGFloat = 1
    var minZoomScale: CGFloat = 0.1
    var maxZoomScale: CGFloat = 1

    // use these if nothing is in the config
    var frameRate: FrameRate = .fps_24
    var codec: FFmpegCodec = .prores
    var encoder: FFmpegEncoder = .prores
    var pixelFormat: FFmpegPixelFormat = .yuv444p10le
    var muxer: FFmpegMuxer = .mov
    var hasAudio = false

    /// `Config.renderVideoAfterProcessing`, the answer to the pre-processing prompt (nil: never answered), and
    /// `Config.outputResolution`.  Written together with the other video settings by `recordRenderAnswer` and `recordRenderSettings`.
    private(set) var renderVideoAfterProcessing: Bool?
    private(set) var outputResolution: OutputResolution = .original

    /// `Config.intermediateDataDeleted`: the working files (alignments, outlier groups, previews, horizon references) were deleted after a
    /// render, so everything that reads them is off (`WorkingFilesFeature`).  Processing the sequence again makes them again and clears it.
    private(set) var workingFilesGone = false

    /// The question put up after a video render that wrote its video: delete the intermediate files?  nil when none is up.
    var cleanupPrompt: CleanupPrompt?
    /// What the last written video left out, for the render sheet to say; nil when it has every frame.
    var renderedLeftOut: FramesLeftOut?
    /// True for the length of `deleteIntermediateData`: the render sheet says it is deleting, with no buttons.
    var cleanupInProgress = false
    /// A Delete finished (even with an error): the sequence is no longer usable, and closing the render sheet closes it too.
    var cleanedUpAfterRender = false
    /// The video the last render wrote, for the sheet's Reveal.
    var renderedVideoPath: String?
    /// How the sheet shows a file in Finder; a test swaps it.
    var revealer: (String) -> Void = { revealInFinder(path: $0) }

    /// Whether `feature` can run on this sequence: not when it reads working files that were deleted after a render and not yet made again.
    func isAvailable(_ feature: WorkingFilesFeature) -> Bool { feature.isAvailable(workingFilesGone: workingFilesGone) }
    
    var backgroundColor = ViewModel.defaultBackgroundColor

    var frameStateMap: [FrameProcessingState: Set<FrameAirplaneRemover>] = [:]

    // bumped on Stop so in-flight processAll closures know to ignore their final state write
    private(set) var processingGeneration = 0

    /// The highest-numbered frame index among `indexes`; nil when there are none.
    nonisolated static func newest(of indexes: some Sequence<Int>) -> Int? {
        indexes.max()
    }

    /// The newest finished frame: the highest-numbered frame whose state is complete.
    /// nil while no frame is complete.
    var newestCompleteFrameIndex: Int? {
        Self.newest(of: (frameStateMap[.complete] ?? []).map(\.frameIndex))
    }

    /// The longest run of consecutive frame indexes among `indexes`, wherever it starts (the
    /// earliest on a tie), cut to its last `cap`, ascending.  The desktop's
    /// `FrameStateCounts.longestCompleteRun` is the same.
    nonisolated static func longestRun(of indexes: some Sequence<Int>,
                                       cap: Int = ProcessingFlipbook.capacity) -> [Int]
    {
        let sorted = indexes.sorted()
        var best = 0..<0
        var start = 0
        for i in sorted.indices {
            if i > 0 && sorted[i] != sorted[i - 1] + 1 { start = i }
            if i + 1 - start > best.count { best = start..<(i + 1) }
        }
        return Array(sorted[best].suffix(cap))
    }

    /// What the processing dialog's flipbook loops: see `longestRun(of:cap:)`.
    var longestCompleteRun: [Int] {
        Self.longestRun(of: (frameStateMap[.complete] ?? []).map(\.frameIndex))
    }

    // the number of frames that are the given processing state
    func count(for state: FrameProcessingState) -> Int {
        self.frameStateMap[state]?.count ?? 0
    }
    
    var frameSaveQueue = FrameSaveQueue()

    var frameOpacity: Double = 1.0
    
    var videoPlayMode: VideoPlayMode = .forward
    
    var videoPlaying = false

    var leftPanelShowing = true
    var rightPanelShowing = true

    func toggleSidePanels() {
        if leftPanelShowing && rightPanelShowing {
            leftPanelShowing = false
            rightPanelShowing = false
        } else {
            leftPanelShowing = true
            rightPanelShowing = true
        }
    }
    
    var fastAdvancementType: FastAdvancementType = .normal

    // if fastAdvancementType == .normal, fast forward and reverse do a set number of frames
    var fastSkipAmount = 20
    
    var frameWidth: CGFloat = 600 // placeholders until first frame is read
    var frameHeight: CGFloat = 450

    // how long the arrows are
    var outlierArrowLength: CGFloat = 70 // relative to the frame width above

    /// Which detection type this sequence is processed with: its own, from its `config.json`, so a sequence keeps the
    /// one it was made with whatever the preference says now.  The preference (`processingType`) only seeds a new one.
    var detectionType: DetectionType {
        didSet {
            var realConfig = config.config()
            realConfig.detectionType = detectionType
            config.update(realConfig)
        }
    }

    var frameSize: CGSize {
        var ret = CGSize()
        ret.width = frameWidth
        ret.height = frameHeight
        return ret
    }
    
    var arrowLength: CGFloat {
        self.frameWidth/self.outlierArrowLength
    }
    
    var arrowHeight: CGFloat {
        self.frameWidth/self.outlierArrowHeight
    }

    var lineWidth: CGFloat { self.arrowHeight/8 }

    // how high they are (if pointing sideways)
    var outlierArrowHeight: CGFloat = 180
    
    // view class for each frame in the sequence in order
    var frames: [FrameViewModel] = []

    weak var topViewModel: ViewModel? = nil

    var showErrorAlert = false
    var errorMessage: String = ""

    func report(error: String) {
        self.showErrorAlert = true
        self.errorMessage = error
        topViewModel?.report(error: error)
    }

    /// The load failures already shown, so that going back to a frame does not raise the same alert again.
    private var reportedOutlierLoadFailures: Set<String> = []

    /// A frame's saved outliers could not be read: say so once, as the desktop client does.
    func reportOutlierLoadFailure(frameIndex: Int, error: Error) {
        if error is CancellationError { return }
        Log.w("frame \(frameIndex) could not load its outliers: \(error)")
        if reportedOutlierLoadFailures.insert("\(error)").inserted {
            report(error: localized("ui.error_processing_frame", frameIndex, error))
        }
    }

    func outlierLoadSucceeded() { reportedOutlierLoadFailures = [] }

    var initialLoadInProgress = false
    var loadingAllOutliers = false
    var loadingOutliers = false
    
    var numberOfFramesWithOutliersLoaded = 0
    
    var outlierGroupTableRows: [OutlierGroupTableRow] = []
    var outlierGroupWindowFrame: FrameAirplaneRemover?

    var selectedOutliers = Set<OutlierGroupTableRow.ID>()

    var selectionMode = ToolType.remove {
        didSet {
            // the outlier tools read the outlier groups, which a cleanup deletes
            if workingFilesGone, selectionMode != .none {
                selectionMode = .none
                return
            }
            if selectionMode == .removeFromTrash {
                shouldShowTrash = true
            }
        }
    }
    var renderingCurrentFrame = false

    var isProcessingFrames = false {
        didSet {
            sleepHold.set(.run, active: isProcessingFrames)
            // A run that has ended, however it ended, is not paused.
            if !isProcessingFrames { isPaused = false }
        }
    }

    /// Whether the run that is going is paused: it starts no new operations until it is resumed.
    private(set) var isPaused = false

    /// Cancels of an earlier run that are still being waited out.  A pause asked for meanwhile is not put on the builder
    /// yet: a suspended queue would never let go of the cancelled operations.
    @ObservationIgnored private var drainsInProgress = 0

    /// Pause Processing: the operations already running finish, and nothing new starts until `resumeProcessing`.
    /// Extracting a video's frames carries on.  Nothing happens without a run.
    func pauseProcessing() {
        guard isProcessingFrames, !isPaused else { return }
        // where the steps are now, which the estimates stand still at
        stepRates.observe(processingSteps)
        stepRates.setPaused(true)
        isPaused = true
        applyPauseToBuilder()
    }

    /// Resume Processing: carry on with the paused run.
    func resumeProcessing() {
        guard isProcessingFrames, isPaused else { return }
        stepRates.setPaused(false)
        isPaused = false
        applyPauseToBuilder()
    }

    /// Make the builder's queue match `isPaused`, for the run that is going.
    private func applyPauseToBuilder() {
        guard isProcessingFrames, drainsInProgress == 0 else { return }
        if isPaused {
            frameGraphBuilder.pause()
        } else {
            frameGraphBuilder.resume()
        }
    }
    /// What "Processing N more frames" says: the frames that are not complete yet.  It counted from a number nothing ever
    /// set, so it said the whole sequence's length for the whole run.
    var framesLeftToProcess: Int { max(0, frames.count - count(for: .complete)) }

    var isRenderingVideo = false {
        didSet { sleepHold.set(.render, active: isRenderingVideo) }
    }

    /// How far the video render has got, 0...1, for the menu-bar wand; the render sheet keeps
    /// its own copy for its bar.  Only meaningful while `isRenderingVideo`.
    var videoRenderFraction = 0.0
    /// How many edited frames a render is still waiting to have written; 0 once it encodes.
    var videoRenderSavingCount = 0
    /// How long that number may stay where it is before the render fails.  Tests shorten it.
    @ObservationIgnored var videoRenderSaveStallTimeout: TimeInterval = 600

    var hasPendingWork: Bool {
        isProcessingFrames ||
        isRenderingVideo ||
        isApplyingDecisionTree ||
        frameSaveQueue.savingCount > 0 ||
        frameSaveQueue.pendingSavingCount > 0 ||
        frameSaveQueue.purgatoryCount > 0
    }

    var pendingWorkDescription: String {
        var parts: [String] = []
        // classifying every frame is the same kind of work to the person closing, and has no words of its own
        if isProcessingFrames || isApplyingDecisionTree { parts.append(localized("ui.pending.processing_frames")) }
        if isRenderingVideo { parts.append(localized("ui.pending.rendering_video")) }
        let saving = frameSaveQueue.savingCount + frameSaveQueue.pendingSavingCount + frameSaveQueue.purgatoryCount
        if saving > 0 {
            parts.append(saving == 1
                           ? localized("ui.pending.saving_frame_one")
                           : localized("ui.pending.saving_frames_many", saving))
        }
        return parts.joined(separator: ", ")
    }
    
    var ignoreLowerPixels: CGFloat = 0

    var outlierOpacity = 1.0

    var trashOpacity = 0.7

    var interactionMode: InteractionMode = .scrub {
        didSet {
            if oldValue == .edit, interactionMode != .edit { closeHorizonPainterOnLeavingEditMode() }
            updateFullSizeLinesFrame()
        }
    }

    /// The painter lives in the edit view, and so does the "change frame?" alert: left open behind another mode it would
    /// hold back every frame change with no question shown.  So it closes, saving as it does for H (the toolbar's
    /// `onDisappear`).  The startup painter has its own Continue / Cancel, and the mode picker is off while it is up.
    private func closeHorizonPainterOnLeavingEditMode() {
        guard isShowingHorizonPainter, horizonPainterMode == .normal else { return }
        isShowingHorizonPainter = false
        horizonPaintingStarted = false
        pendingHorizonFrameChange = nil
    }

    /// Off while the startup horizon painter is up, as the mode menu items are.
    var modeSwitchingDisabled: Bool { isShowingHorizonPainter && horizonPainterMode == .startup }

    /// How many saves closing the painter has started, and the last one.
    @ObservationIgnored private(set) var painterCloseSaveCount = 0
    @ObservationIgnored private(set) var painterCloseSave: Task<Void, Never>?

    /// The automatic save of a painter closed with a horizon on it that was neither saved nor cancelled.
    func saveHorizonOnPainterClose(frame: FrameAirplaneRemover, paintedY: [Int?], width: Int, height: Int,
                                   interaction: HorizonPaintInteraction?)
    {
        painterCloseSaveCount += 1
        painterCloseSave = Task {
            await reportingHorizonSaveFailure {
                try await frame.saveHorizonReferenceMask(paintedYPerColumn: paintedY,
                                                         viewWidth: width,
                                                         viewHeight: height,
                                                         interaction: interaction)
                if frames.indices.contains(frame.frameIndex) { noteHorizonReferenceSaved(frames[frame.frameIndex]) }
            }
        }
    }

    /// What every saved reference horizon records: the frame has a user horizon (which the next save counts as a reference, and
    /// the "Show:" picker offers) and its overlays show it.
    func noteHorizonReferenceSaved(_ frameView: FrameViewModel) {
        frameView.existingImages.insert(.userHorizon)
        frameView.refreshHorizonOverlay()
        frameView.refreshFrameHorizonOverlay()
    }

    /// The one frame view holding full-size horizon lines: the current frame while the edit view is up.
    @ObservationIgnored private weak var fullSizeLinesFrame: FrameViewModel?

    /// Moves the full-size horizon lines to the frame the edit view shows, dropping the last one's.
    private func updateFullSizeLinesFrame() {
        let view = interactionMode == .edit && frames.indices.contains(currentIndex) ? frames[currentIndex] : nil
        guard view !== fullSizeLinesFrame else { return }
        fullSizeLinesFrame?.isCurrentFrame = false
        fullSizeLinesFrame = view
        view?.isCurrentFrame = true
    }

    // Multi-frame selection. Always contains currentIndex when non-empty.
    // Count > 1 means a genuine multi-selection is active.
    // The selection is part of the outlier window: a newly selected frame loads its full groups,
    // and one dropped from the selection may be released.
    var selectedFrameIndices: Set<Int> = [] {
        didSet { if oldValue != selectedFrameIndices { updateOutlierWindow() } }
    }

    var isMultiSelecting: Bool { selectedFrameIndices.count > 1 }

    var sortedSelectedIndices: [Int] { selectedFrameIndices.sorted() }

    // Scale factor for grid-mode cells relative to the preview image size
    var gridThumbnailScale: CGFloat = 0.3

    // The scale at which gridHorizonOverlays were last generated on each frame.
    // Zero means it has never been generated.
    var gridHorizonRenderedScale: CGFloat = 0

    /// Regenerate grid horizon overlays on all frames that have horizon data,
    /// sized to match the current grid cell dimensions at `scale`.
    func refreshGridHorizonOverlays(at scale: CGFloat) {
        gridHorizonRenderedScale = scale
        let w = max(1, Int(CGFloat(config.config().previewWidth)  * scale))
        let h = max(1, Int(CGFloat(config.config().previewHeight) * scale))
        for frameView in frames where !frameView.horizonOverlays.isEmpty {
            frameView.refreshGridHorizonOverlay(width: w, height: h)
        }
    }

    var previousInteractionMode: InteractionMode? = nil

    var previousFrameViewMode = FrameViewMode.final

    // should we show full resolution images on the main frame?
    // faster low res previews otherwise
    var showFullResolution = false

    var showFilmstrip = true

    // causes tapping an outlier to open a dialog with multiple choices
    var multiChoice = false

    var videoPlaybackFramerate = 30

    var multiSelectSheetShowing = false

    var renderVideoSheetShowing = false

    // when true, the next presentation of `renderVideoSheetShowing` should
    // immediately kick off rendering with the current settings instead of
    // showing the settings/choice view.
    var renderVideoAutoStart = false

    // what the user chose in the pre-processing prompt's options step, for the
    // automatic render that `renderVideoAutoStart` asks for: the render sheet
    // starts from it and not from the config.  Nil for any other render.
    var renderVideoAutoChoice: RenderChoice?

    // controls the "render video after processing?" sheet shown before
    // processing begins.
    var preProcessingRenderPromptShowing = false

    // which step of that sheet is showing (the question, or the render options
    // after Yes), and the choice made there until the run ends.
    var preProcessingFlow = PreProcessingRenderFlow()

    // controls the "processing complete, render video?" sheet shown after
    // processing finishes.
    var postProcessingRenderPromptShowing = false

    // set by the pre-processing prompt's "Yes" button — when processing
    // finishes successfully, automatically start a video render.
    private var autoRenderAfterProcessing = false
    // false for a run whose user has already said no to a video (see `beginProcessing`)
    private var askAboutRenderingWhenDone = true

    /// When `true` the horizon-painting overlay is shown over the frame view.
    var isShowingHorizonPainter = false

    /// Whether the user has put any paint on the horizon painter's current frame.  Mirrored
    /// from the painter's `HorizonPaintState` by `FrameEditView`, because the paint state
    /// lives in that view and `currentIndex` has to be able to ask.
    var horizonPaintingStarted = false

    /// The frame a change of `currentIndex` was headed for when it was held back because
    /// painting had started; non-nil while the "change frame?" alert is up.
    var pendingHorizonFrameChange: Int?

    /// Set by the callers that move the frame on purpose mid-paint (the startup flow's
    /// advance), so they are not asked about.
    private var horizonFrameChangeApproved = false

    /// Set while a held-back frame change is being put back.
    @ObservationIgnored private var revertingHeldFrameChange = false

    /// A modal panel (the processing dialog, the re-open progress panel) is over the window.
    /// Nothing under it should answer to a key.
    var isProcessingModalUp: Bool {
        (processingModalShowing && isProcessingFrames)
            || (sequenceProgressModalShowing && !isProcessingFrames)
    }

    /// Mirrors of dialogs whose presentation is `@State` of the view that raises them, so
    /// `isDialogUp` can count them.
    var toolHelpShowing = false
    var changeModeShowing = false
    var customLimitsShowing = false

    /// A dialog is on screen, so no single-key hotkey acts.  Every sheet, alert and popover of the
    /// main window is counted here or in `ViewModel.isAppDialogUp` (`DialogHotkeyTests` holds the
    /// list).  Banners, the secondary windows and the horizon painter are not dialogs.
    var isDialogUp: Bool {
        presentsInitialInstructions || shouldShowProcessingSettings || renderVideoSheetShowing
          || preProcessingRenderPromptShowing || postProcessingRenderPromptShowing
          || multiSelectSheetShowing || multiChoiceSheetShowing
          || isHorizonSubmissionPromptUp || presentsRefinementPrompt || pendingHorizonFrameChange != nil
          || toolHelpShowing || changeModeShowing || customLimitsShowing
          || showErrorAlert || isProcessingModalUp
          || (topViewModel?.isAppDialogUp ?? false)
    }

    /// Whether the single-key menu shortcuts (modes, tools, remove/keep/render ...) act.
    /// Off under a dialog, and off while painting a horizon, where `s` would leave the
    /// edit aside and `space` or `r` would change what is happening under the brush.
    var menuHotkeysEnabled: Bool { !isDialogUp && !isShowingHorizonPainter }

    /// Tab, caught outside the menu (`TabCatcher`).  False, and nothing done, under a dialog.
    func handleTab() -> Bool {
        guard !isDialogUp else { return false }
        toggleSidePanels()
        return true
    }

    /// The commands that write one frame's image at once (Render This Frame, the one-frame decision tree) are off during a
    /// run, which writes the frames itself.
    var canWriteOneFrame: Bool { menuHotkeysEnabled && !isProcessingFrames }

    /// The user answered the "change frame?" alert: yes.
    func confirmHorizonFrameChange() {
        guard let target = pendingHorizonFrameChange else { return }
        pendingHorizonFrameChange = nil
        horizonFrameChangeApproved = true
        currentIndex = target
        horizonFrameChangeApproved = false
    }

    /// The user answered the "change frame?" alert: keep painting.
    func cancelHorizonFrameChange() { pendingHorizonFrameChange = nil }

    /// Differentiates how the horizon painter was opened.
    var horizonPainterMode: HorizonPainterMode = .normal

    /// Which screen the startup sheet should display.  Owned by the view model
    /// (rather than `@State` inside `StartupView`) so that the painter exit
    /// flow can re-route the sheet synchronously without racing against
    /// SwiftUI's `.onAppear` on sheet re-presentation.
    var startupState: StartupState = .horizon

    /// Frame indices (in the sequence) that the user has chosen to paint horizons for
    /// during the startup flow. Empty for the static single-frame case.
    var horizonPainterStartupFrameIndices: [Int] = []

    /// Which position in `horizonPainterStartupFrameIndices` is currently being painted.
    var horizonPainterStartupFramePosition: Int = 0

    /// Last sky/ground brush mode chosen by the user in the horizon painter.
    /// Persisted here so it survives the painter being closed and reopened.
    var horizonPainterIsErasing: Bool = false

    /// Mirror `horizonPainterStartupFrameIndices` / `...FramePosition` into the config, so a
    /// selection the user is part way through survives the session.
    ///
    /// Written on every step rather than once at the end, because the session this protects
    /// against does not get to run any cleanup: it was killed, or quit, mid-paint.
    private func recordStartupHorizonProgress() {
        var cfg = config.config()
        cfg.startupHorizonFrameIndices = horizonPainterStartupFrameIndices
        cfg.startupHorizonFramePosition = horizonPainterStartupFramePosition
        config.update(cfg)
    }

    // MARK: - Horizon submission

    /// What has been saved from the painter, and the dialog offering to send it.
    let horizonSubmission = HorizonSubmissionFlow()

    /// Whether there is anywhere to send a submission; nothing is offered otherwise.  The services below are the app's,
    /// and tests replace them.
    @ObservationIgnored var horizonRelayConfigured = HorizonSubmissionUploader.shared.isConfigured
    @ObservationIgnored var horizonSubmissionQuestion: HorizonSubmissionQuestion? = nil
    @ObservationIgnored var horizonUploads: HorizonSubmissionUploads? = nil
    @ObservationIgnored var horizonSubmissionBackend: (@MainActor () -> (any HorizonSubmissionBackend)?)? = nil

    /// The one-time question or the dialog is up: what comes next is in place underneath, and is not presented yet.
    var isHorizonSubmissionPromptUp: Bool {
        horizonSubmission.dialog != nil || (horizonSubmissionQuestion?.isShowing ?? false)
    }

    var presentsInitialInstructions: Bool { shouldShowInitialInstructions && !isHorizonSubmissionPromptUp }

    var presentsRefinementPrompt: Bool {
        showHorizonRefinementPrompt && !isHorizonSubmissionPromptUp && !isShowingHorizonPainter
    }

    /// Note an explicit save of the painter's.  `automatic` is the automatic line in the same view: what was kept from
    /// before the user's edit, else the painter's first fit.
    func recordHorizonSave(frameIndex: Int, line: [Int?], width: Int, height: Int, automatic: [Int?]?) {
        let corrected = automatic.map {
            HorizonSubmissionPrompt.isCorrected(saved: line, automatic: $0, height: height)
        } ?? false
        let deviation = automatic.flatMap {
            HorizonSubmissionPrompt.meanDeviation(saved: line, automatic: $0, height: height)
        }
        Log.i("horizon submission: save of frame \(frameIndex): "
              + (deviation.map { "mean deviation from the automatic line \(String(format: "%.2f", $0 * 100))% of the height "
                                 + "(counts as differing over \(HorizonSubmissionPrompt.correctionThreshold * 100)%)" }
                 ?? "no automatic line to compare with") + ", corrected \(corrected)")
        horizonSubmission.record(HorizonSave(frameIndex: frameIndex, corrected: corrected,
                                             line: line, width: width, height: height))
    }

    /// The painting is finished: offer to send what was corrected.  Called while the painter's mode and frames are
    /// still those of the painting.
    func offerHorizonSubmission(savedFrameIndex: Int) {
        guard let question = horizonSubmissionQuestion, let uploads = horizonUploads else {
            Log.w("horizon submission: no question or upload queue on this view model, nothing offered")
            horizonSubmission.clear()
            return
        }
        let current = config.config()
        let sequence = frames.lazy.compactMap(\.frame).first?.imageAccessor.imageSequence
        let override = horizonSubmissionBackend
        horizonSubmission.offer(
          savedFrameIndex: savedFrameIndex,
          isStationary: !current.tripodHeadWasMoving,
          startupIndices: horizonPainterMode == .startup ? horizonPainterStartupFrameIndices : nil,
          relayConfigured: horizonRelayConfigured,
          question: question,
          backend: {
              if let override { return override() }
              return sequence.map { LiveHorizonSubmissionBackend(config: current, imageSequence: $0) }
          },
          preview: { index, thumbnail in
              guard let sequence else { return nil }
              let paths = await sequence.filenames
              guard paths.indices.contains(index) else { return nil }
              return await HorizonSubmissionPreview.load(paths[index], maxPixelSize: thumbnail ? 200 : 1200)
          },
          line: { [weak self] index, width, height in
              guard let frame = await self?.horizonSubmissionFrame(index) else { return nil }
              do {
                  return try await frame.loadExistingHorizonReferenceAsViewY(viewWidth: width, viewHeight: height)
              } catch {
                  Log.w("horizon submission: could not read the horizon of frame \(index): \(error)")
                  return nil
              }
          },
          send: { backend, options, count in uploads.submit(backend, options, horizonCount: count) },
          reopen: { [weak self] request, shown in self?.backToHorizonPainting(request, frameIndex: shown) })
    }

    private func horizonSubmissionFrame(_ index: Int) -> FrameAirplaneRemover? {
        frames.indices.contains(index) ? frames[index].frame : nil
    }

    /// The dialog's *Back to painting*: the painter again, on the frame the dialog shows, which loads what was saved there.
    func backToHorizonPainting(_ request: HorizonSubmissionRequest, frameIndex: Int) {
        if let indices = request.startupIndices {
            horizonPainterStartupFrameIndices = indices
            horizonPainterStartupFramePosition = max(0, indices.count - 1)
            recordStartupHorizonProgress()
            horizonPainterMode = .startup
        } else {
            horizonPainterMode = .normal
        }
        shouldShowInitialInstructions = false
        horizonFrameChangeApproved = true
        currentIndex = frameIndex
        horizonFrameChangeApproved = false
        interactionMode = .edit
        isShowingHorizonPainter = true
    }

    /// Called by the horizon painter toolbar when the user confirms a horizon
    /// during the startup flow — marks the reference saved and advances to the
    /// removal step.  For static sequences also sets the hasStaticReferenceHorizon flag.
    func continueToRemovalFromHorizonPainter() {
        if !config.config().tripodHeadWasMoving {
            var cfg = config.config()
            cfg.hasStaticReferenceHorizon = true
            config.update(cfg)
            // Refresh every frame so the filmstrip thumbnails and the main
            // frame edit view both pick up the global reference horizon and
            // display it as a blue line.  (Only the current frame makes full-size
            // lines, here and wherever else they are asked for.)

            for frameView in frames {
                frameView.refreshHorizonOverlay()
                frameView.refreshFrameHorizonOverlay()
            }
        }
        horizonPainterMode = .normal
        horizonPainterStartupFrameIndices = []
        horizonPainterStartupFramePosition = 0
        recordStartupHorizonProgress()   // now empty: nothing left to resume
        startupState = .removal
        isShowingHorizonPainter = false
        shouldShowInitialInstructions = true
    }

    /// Called by the horizon painter toolbar Cancel in startup flow — returns
    /// the user to the "Was the camera moving?" question.
    func returnToMovingViewFromHorizonPainter() {
        horizonPainterMode = .normal
        horizonPainterStartupFrameIndices = []
        horizonPainterStartupFramePosition = 0
        recordStartupHorizonProgress()   // the user backed out; there is nothing to resume
        horizonSubmission.clear()
        startupState = .moving
        isShowingHorizonPainter = false
        shouldShowInitialInstructions = true
    }

    /// Begins the moving-video startup horizon flow: calculates evenly-spaced frame
    /// indices, navigates to the first one, and opens the painter.
    func startMovingHorizonStartupFlow(count: Int) {
        let indices = Self.calculateFrameIndices(count: count, total: imageSequenceSize)
        horizonSubmission.clear()
        horizonPainterStartupFrameIndices = indices
        horizonPainterStartupFramePosition = 0
        recordStartupHorizonProgress()
        if let first = indices.first { currentIndex = first }
        horizonPainterMode = .startup
        shouldShowInitialInstructions = false
        isShowingHorizonPainter = true
    }

    /// Begins the static single-horizon startup flow — `SelectHorizonView`'s "Yes".
    ///
    /// The one frame goes through the same list as the moving flow's several, so that an
    /// interrupted session resumes by the same route.  A one element list changes nothing
    /// downstream: everything that distinguishes the two flows asks for `count > 1`, and the
    /// painter's "is there another frame after this one" test is false either way.
    func startStaticHorizonStartupFlow() {
        horizonSubmission.clear()
        horizonPainterStartupFrameIndices = [currentIndex]
        horizonPainterStartupFramePosition = 0
        recordStartupHorizonProgress()
        horizonPainterMode = .startup
        shouldShowInitialInstructions = false
        isShowingHorizonPainter = true
    }

    /// Re-open a hand-painted horizon selection the last session did not finish, putting the
    /// painter back on the frame it stopped at.
    ///
    /// Returns whether it took over.  When it did, the caller must not raise the re-open
    /// progress panel or start processing: the horizons the user asked to define are still
    /// missing, and running without them silently substitutes the automatic detection they
    /// had already turned down.
    ///
    /// The painted horizons themselves are already on disk in `horizonReference/`, so
    /// nothing is re-painted — only the frames after `startupHorizonFramePosition` are
    /// still to do.
    func resumeStartupHorizonSelectionIfUnfinished() -> Bool {
        let cfg = config.config()
        let indices = cfg.startupHorizonFrameIndices
        let position = cfg.startupHorizonFramePosition
        guard let frameIndex = Self.startupHorizonResumeFrame(indices: indices,
                                                              position: position,
                                                              frameCount: frames.count)
        else { return false }

        Log.i("resuming hand painted horizon selection at \(position + 1) of \(indices.count)")

        horizonPainterStartupFrameIndices = indices
        horizonPainterStartupFramePosition = position
        currentIndex = frameIndex
        horizonPainterMode = .startup
        shouldShowInitialInstructions = false
        // The painter is an overlay on `FrameEditView`, which only exists in edit mode — a
        // re-opened sequence starts in `.scrub`, where setting the flag below would show
        // nothing at all.  Same trap as the sheets; see `enterEditMode`.
        interactionMode = .edit
        isShowingHorizonPainter = true
        return true
    }

    /// The frame a recorded horizon selection should resume on, or nil when there is
    /// nothing to resume.
    ///
    /// Nil for a selection that was never started (empty list) or that ran to the end (the
    /// list is cleared then, so a position past it means the record is inconsistent) — and
    /// for a frame the sequence does not have.  That last one is not paranoia for its own
    /// sake: config.json can be hand edited, and a sequence can be re-extracted at a
    /// different length while its config survives, either of which would trap on `frames[]`.
    static func startupHorizonResumeFrame(indices: [Int],
                                          position: Int,
                                          frameCount: Int) -> Int?
    {
        guard position >= 0, position < indices.count else { return nil }
        let frameIndex = indices[position]
        guard frameIndex >= 0, frameIndex < frameCount else {
            Log.w("startup horizon selection names frame \(frameIndex) of \(frameCount); not resuming")
            return nil
        }
        return frameIndex
    }

    /// Advances to the next frame in the startup horizon flow.  Called after the
    /// user hits Continue on a frame that still has successors.
    func advanceToNextStartupHorizonFrame() {
        horizonPainterStartupFramePosition += 1
        recordStartupHorizonProgress()
        guard horizonPainterStartupFramePosition < horizonPainterStartupFrameIndices.count else { return }
        horizonFrameChangeApproved = true
        currentIndex = horizonPainterStartupFrameIndices[horizonPainterStartupFramePosition]
        horizonFrameChangeApproved = false
        // FrameEditView watches currentIndex while painter is open in startup mode
        // and resets the HorizonPaintState for the new frame automatically.
    }

    /// How many reference horizons to suggest painting for a moving sequence of `total`
    /// frames.  A moving camera drifts further over a longer sequence, so one reference is
    /// never enough, but asking for one every N frames makes the suggestion grow without
    /// bound: a 5000 frame sequence would ask for over forty hand painted horizons.
    ///
    /// `sqrt(total/10)` grows slowly enough to stay reasonable while still tracking the
    /// length: 12 for the 1450 frame sequence that 12 was measured to work well on, 14 at
    /// 2000, 22 at 5000.  The floor of 3 keeps the old fixed suggestion for anything under
    /// about 120 frames, where the spacing is already tight.
    ///
    /// A suggestion only — the stepper beside it lets the user pick any count up to `total`,
    /// and what they pick is remembered as a multiple of this baseline.  See
    /// `preferredMovingHorizonCount(total:multiplier:)`.
    static func suggestedMovingHorizonCount(total: Int) -> Int {
        guard total > 0 else { return 1 }
        let scaled = Int((Double(total) / 10).squareRoot().rounded())
        return min(max(3, scaled), total)
    }

    /// `suggestedMovingHorizonCount(total:)` bent by what the user picked last time, as
    /// recorded in `UserPreferences.movingHorizonCountMultiplier`.  A `nil` multiplier —
    /// the user has never moved the stepper — leaves the suggestion alone.
    ///
    /// The floor of 3 in the baseline deliberately does not apply here: a user who asked for
    /// fewer references than star suggests gets fewer, down to one.  The result is still
    /// bounded by the sequence, since the stepper cannot offer more horizons than frames.
    static func preferredMovingHorizonCount(total: Int, multiplier: Double?) -> Int {
        let baseline = suggestedMovingHorizonCount(total: total)
        guard let multiplier, multiplier > 0, multiplier.isFinite else { return baseline }
        let ceiling = max(1, total)
        // capped as a Double before it becomes an Int: nothing stops a hand-edited
        // preferences file from holding a multiplier that scales past what an Int can
        // hold, and that conversion traps rather than clamping
        let scaled = (Double(baseline) * multiplier).rounded()
        guard scaled < Double(ceiling) else { return ceiling }
        return max(1, Int(scaled))
    }

    /// What to record when the user picks `chosen` horizons for a sequence of `total` frames:
    /// how their choice compares to what star suggested for that length.
    ///
    /// Deliberately unclamped.  A multiplier is only ever produced from a count the user
    /// actually dialled in, and clamping it would mean re-opening that same sequence offered
    /// a different number than the one they chose.
    static func movingHorizonCountMultiplier(chosen: Int, total: Int) -> Double {
        Double(chosen) / Double(suggestedMovingHorizonCount(total: total))
    }

    /// The horizon count to offer for this sequence, personalised by the stored preference.
    var preferredMovingHorizonCount: Int {
        Self.preferredMovingHorizonCount(total: imageSequenceSize,
                                         multiplier: userPreferences.movingHorizonCountMultiplier)
    }

    /// Remember that the user asked for `chosen` horizons on a sequence this long, so that a
    /// sequence of a different length gets proportionally more or fewer next time.  Called on
    /// every step, so the preference survives even if the user abandons the prompt afterwards.
    func recordMovingHorizonCount(_ chosen: Int) {
        userPreferences.movingHorizonCountMultiplier =
          Self.movingHorizonCountMultiplier(chosen: chosen, total: imageSequenceSize)
    }

    private static func calculateFrameIndices(count: Int, total: Int) -> [Int] {
        guard count > 0, total > 0 else { return [] }
        if count == 1 { return [0] }
        if count >= total { return Array(0..<total) }
        return (0..<count).map { i in
            Int((Double(i) * Double(total - 1) / Double(count - 1)).rounded())
        }
    }

    var showAllFrameViewModes = false

    var multiSelectionType: MultiSelectionType = .all
    var multiSelectionRemovalType: MultiSelectionRemovalType = .keep

    var multiChoiceSheetShowing = false
    var multiChoicePaintType: MultiChoicePaintType = .keep
    var multiChoiceType: MultiSelectionType = .all

    // the outlier grop we're starting a multi choice from
    var multiChoiceOutlierView: OutlierGroupView?
    
    var selectionStart: CGPoint? 
    var selectionEnd: CGPoint?
    
    var number_of_frames: Int = 50

    // MARK: frames that are still being extracted

    /// Where this sequence's frames come from; for a video that is still being extracted, which of them are there yet.
    var frameSource: FrameSource?
    /// The frames that are extracted.  Everything, for an image sequence.
    var extractedFrames = IndexSet()
    /// How far the extraction has got; nil for an image sequence.
    var extractionProgress: FrameExtractionProgress? {
        didSet { updateExtractionSleepHold() }
    }
    /// Why the extraction failed, when it did.
    var extractionError: String? {
        didSet { updateExtractionSleepHold() }
    }
    /// An extraction that is going holds off system sleep; one that is complete or has failed does not.
    private func updateExtractionSleepHold() {
        let running = extractionProgress.map { !$0.isComplete } ?? false
        sleepHold.set(.extraction, active: running && extractionError == nil)
    }
    @ObservationIgnored private var extractionWatch: Task<Void, Never>?

    /// Whether a video is still being extracted (the progress strip is up, and frames may be missing).
    var isExtractingFrames: Bool {
        guard let progress = extractionProgress else { return false }
        return !progress.isComplete || extractionError != nil
    }

    /// What a run says while the video it works on is still being extracted, so that it is not taken for a hang; nil otherwise.
    var waitingForFramesText: String? {
        guard isExtractingFrames, let progress = extractionProgress, progress.total > 0 else { return nil }
        return localized("ui.processing_waiting_for_frames", progress.extracted * 100 / progress.total)
    }

    func isExtracted(_ frameIndex: Int) -> Bool {
        !isExtractingFrames || extractedFrames.contains(frameIndex)
    }

    var isCurrentFrameExtracted: Bool { isExtracted(currentIndex) }

    /// Frames the video has given up: their originals are on disk now, which a frame surveyed before they were cannot know.
    private func framesExtracted(_ indices: IndexSet) {
        extractedFrames.formUnion(indices)
        for index in indices where index < frames.count { frames[index].originalExtracted() }
    }

    /// Subscribes to the source's events, if frames are still arriving.  Frames the video has not given up yet are marked on their view
    /// models; as they arrive they are marked back, and their previews and thumbnails are queued.
    func startWatchingExtraction() {
        guard let source = frameSource, extractionWatch == nil else { return }
        guard !source.progress.isComplete else {
            // It can finish while the sequence is still loading, after the first frames looked for their originals.
            framesExtracted(source.availableFrames)
            return
        }
        extractedFrames = IndexSet()
        framesExtracted(source.availableFrames)
        extractionProgress = source.progress
        for index in 0..<frames.count where !extractedFrames.contains(index) { frames[index].isExtracted = false }
        // The frames the video already had when it was opened never had previews made for them as they arrived.
        queueMissingPreviews(for: extractedFrames)
        prioritizeForUser()
        extractionWatch = Task { [weak self] in
            for await event in source.events() {
                guard let self else { return }
                switch event {
                case .snapshot(let available, _, _):
                    // What arrived between the look above and this subscription is only said here.
                    let missed = available.subtracting(self.extractedFrames)
                    self.framesExtracted(missed)
                    self.queueMissingPreviews(for: missed)
                case .framesAvailable(let set):
                    self.framesExtracted(set)
                    self.queueMissingPreviews(for: set)
                case .progress(let progress):
                    self.extractionProgress = progress
                case .frameCountSettled, .frameFailed: break
                case .failed(let message):
                    self.extractionError = message
                    self.extractionProgress = source.progress
                case .finished:
                    self.extractionProgress = source.progress
                    self.extractionWatch = nil
                }
            }
        }
    }

    /// Asks the source for the frame on screen and the ones around it first.  A no-op unless frames are still arriving.
    func prioritizeForUser() {
        guard let source = frameSource, isExtractingFrames else { return }
        let reach = max(8, min(frames.count, 24))
        let near = Array(max(0, currentIndex - reach)...min(frames.count - 1, currentIndex + reach))
        source.prioritize([currentIndex], reason: .userViewing)
        source.prioritize(near.filter { $0 != currentIndex && !extractedFrames.contains($0) }, reason: .userNearby)
    }

    /// Preview and thumbnail operations for frames that have just been extracted, at the back of the queue like the ones made at open.
    private func queueMissingPreviews(for indices: IndexSet) {
        let wanted = indices.filter { $0 < frames.count }.map { frames[$0] }
        guard !wanted.isEmpty else { return }
        let task = Task.detached(priority: .utility) { [wanted] in
            for frameView in wanted {
                if Task.isCancelled { return }
                guard let frame = await frameView.frame else { continue }
                let imageAccessor = frame.imageAccessor
                let previewUnit = await frame.configManager.config().workingFrameBytes
                for (mode, size) in [(FrameViewMode.original, ImageDisplaySize.preview), (.original, .thumbnail)]
                where imageAccessor.urlForImage(frameIndex: frame.frameIndex, ofType: mode, atSize: .original) != nil
                        && imageAccessor.urlForImage(frameIndex: frame.frameIndex, ofType: mode, atSize: size) == nil
                {
                    let op = PreviewOp(
                      frameView: frameView,
                      imageAccessor: imageAccessor,
                      frameIndex: frame.frameIndex,
                      type: mode,
                      size: size,
                      rawImageBytes: previewUnit
                    ) { errorString in
                        Log.e("frame \(frame.frameIndex) unable to create preview: \(errorString)")
                    }
                    op.queuePriority = .veryLow
                    await frameGraphBuilder.add(operation: op)
                }
            }
        }
        keepPreviewTask(task)
    }

    private func keepPreviewTask(_ task: Task<Void, Never>) {
        if isDisabled { task.cancel() } else { previewTasks.append(task) }
    }

    // the frame number of the frame we're currently showing
    var currentIndex = 0 {
        didSet {
            if revertingHeldFrameChange { return }
            // Paint on a horizon reference belongs to the frame it was painted on: moving
            // off it by any route (filmstrip, arrows, playback) is held back and asked about.
            if oldValue != currentIndex,
               isShowingHorizonPainter,
               horizonPaintingStarted,
               !horizonFrameChangeApproved
            {
                pendingHorizonFrameChange = currentIndex
                // `@Observable` makes this a new observed write, which runs this didSet again: without the flag it
                // recursed until the stack ran out.
                revertingHeldFrameChange = true
                currentIndex = oldValue
                revertingHeldFrameChange = false
                return
            }
            if oldValue != currentIndex { prioritizeForUser() }
            if oldValue != currentIndex { updateOutlierWindow() }
            updateFullSizeLinesFrame()
            if currentIndex >= 0,
               currentIndex < self.frames.count
            {
                if let method = self.frames[currentIndex].frameObserver.cleanMethod {
                    switch method {
                    case .automatic(let useOutliers):
                        self._currentFrameHighLevelCleanMethod = .automatic
                        self._currentFrameAutoPreservationMode = useOutliers ? .yes : .no
                        
                    case .selective, .dirty:
                        self._currentFrameHighLevelCleanMethod = HighLevelCleanMethod(method)
                        self._currentFrameAutoPreservationMode = .no
                    }
                    
                } else {
                    switch self.currentFrameCleanMethod {
                    case .automatic(let useOutliers):
                        self._currentFrameHighLevelCleanMethod = .automatic
                        self._currentFrameAutoPreservationMode = useOutliers ? .yes : .no

                    case let method:
                        self._currentFrameHighLevelCleanMethod = HighLevelCleanMethod(method)
                        self._currentFrameAutoPreservationMode = .no
                    }
                }
            }
        }
    }

    // for final processing of outliers
    var numberOfNeighborFrames: Int {
        didSet {
            var realConfig = config.config()
            realConfig.numberFinalProcessingNeighborsNeeded = numberOfNeighborFrames
            config.update(realConfig)
        }
    }

    // used when camera is not moving for merging earth
    var numberStaticNeighborFrames: Int {
        didSet {
            var realConfig = config.config()
            realConfig.numberStaticNeighborFrames = numberStaticNeighborFrames
            config.update(realConfig)
        }
    }

    // for alignment
    var numberOfAlignedNeighborFrames: Int {
        didSet {
            var realConfig = config.config()
            realConfig.numberAlignedNeighborFrames = numberOfAlignedNeighborFrames
            config.update(realConfig)
        }
    }

    var horizonDetectionEnabled: Bool {
        didSet {
            var realConfig = config.config()
            realConfig.horizonDetectionEnabled = horizonDetectionEnabled
            config.update(realConfig)
        }
    }

    var sceneType: SceneType {
        get {
            if horizonDetectionEnabled {
                .skyHorizon
            } else {
                .skyOnly
            }
        }
        set {
            switch newValue {
            case .skyOnly:
                self.horizonDetectionEnabled = false
            case .skyHorizon:
                self.horizonDetectionEnabled = true
            }
        }
    }
    
    // fallback replacement method if not specified per frame
    var cleanMethod: CleanMethod {
        didSet {
            Log.d("didSet cleanMethod \(cleanMethod)")
            var realConfig = config.config()
            realConfig.cleanMethod = cleanMethod
            config.update(realConfig)

            // Update All Frame View Models
            for frame in frames {
                frame.frameObserver.set(
                  cleanMethod: getCleanMethod(
                    forFrame: frame.frameIndex
                  )
                )
            }
            Log.d("didSet cleanMethod \(cleanMethod) done")
        }
    }

    var currentFrameCleanMethod: CleanMethod {
        getCleanMethod(forFrame: currentIndex)
    }
    
    /// A frame's own override is read from `pixelReplacementOverrides`, which the views observe and which holds what the config does (they are set
    /// together in `set(cleanMethod:forFrame:)`); the config is not observable, so the right panel's mode label read from it stayed as it was after
    /// the mode was changed.
    func getCleanMethod(forFrame frame: Int) -> CleanMethod {
        if let value = pixelReplacementOverrides[frame] {
            return value
        } else {
            return config.config().cleanMethod
        }
    }

    var currentFrameHasOverriddenCleanMethod: Bool {
        self.hasOverriddenCleanMethod(forFrame: currentIndex)
    }
    
    func hasOverriddenCleanMethod(forFrame frame: Int) -> Bool {
        pixelReplacementOverrides[frame] != nil
    }
    
    func set(cleanMethod: CleanMethod, forFrame frameIndex: Int) {
        // update the frame view model
        frames[frameIndex].frameObserver.set(cleanMethod: cleanMethod)

        if let frame = frames[frameIndex].frame {
            // a render may need the groups: the outlier window releases none of this frame's while it works
            holdOutliers(of: frameIndex)
            Task {
                await frame.changeCleanMethod(to: cleanMethod)
                endHoldingOutliers(of: frameIndex)
            }
        }
        
        // update local overrides
        pixelReplacementOverrides[frameIndex] = cleanMethod

        // update the config too
        var realConfig = config.config()
        realConfig.pixelReplacementOverrides = pixelReplacementOverrides
        config.update(realConfig)
    }
    
    var pixelReplacementOverrides: [Int:CleanMethod] {
        didSet {
            var realConfig = config.config()
            realConfig.pixelReplacementOverrides = pixelReplacementOverrides
            config.update(realConfig)
        }
    }

    // per-frame overrides for numberStaticNeighborFrames
    var staticNeighborFrameOverrides: [Int:Int] {
        didSet {
            var realConfig = config.config()
            realConfig.staticNeighborFrameOverrides = staticNeighborFrameOverrides
            config.update(realConfig)
        }
    }

    /// The static-neighbor-frame count actually in effect for the current frame
    /// (either an override or the global default).
    var currentFrameStaticNeighborCount: Int {
        staticNeighborFrameOverrides[currentIndex] ?? numberStaticNeighborFrames
    }

    /// True when the current frame has a per-frame override for numberStaticNeighborFrames.
    var currentFrameHasStaticNeighborOverride: Bool {
        staticNeighborFrameOverrides[currentIndex] != nil
    }

    /// Set a per-frame override for numberStaticNeighborFrames on `frameIndex`.
    /// If a merged horizon already exists for that frame, it is invalidated and
    /// recomputed immediately using the new neighbor count.
    func set(staticNeighborFrames count: Int, forFrame frameIndex: Int) {
        staticNeighborFrameOverrides[frameIndex] = count
        var realConfig = config.config()
        realConfig.staticNeighborFrameOverrides = staticNeighborFrameOverrides
        config.update(realConfig)

        Task {
            if frameIndex < frames.count,
               let frame = frames[frameIndex].frame
            {
                await frame.setNumberOfStaticNeighborFrames()
                try? await frame.recomputeMergedHorizonIfExists()
            }
        }
    }

    /// Remove any per-frame override for numberStaticNeighborFrames on `frameIndex`,
    /// reverting it to the global default.  Invalidates and recomputes the merged
    /// horizon if one already exists.
    func clearStaticNeighborFrameOverride(forFrame frameIndex: Int) {
        staticNeighborFrameOverrides.removeValue(forKey: frameIndex)
        var realConfig = config.config()
        realConfig.staticNeighborFrameOverrides = staticNeighborFrameOverrides
        config.update(realConfig)

        Task {
            if frameIndex < frames.count,
               let frame = frames[frameIndex].frame
            {
                await frame.setNumberOfStaticNeighborFrames()
                try? await frame.recomputeMergedHorizonIfExists()
            }
        }
    }

    var cameraMotion: CameraMotion {
        didSet {
            var realConfig = config.config()
            realConfig.tripodHeadWasMoving = cameraMotion != .fixed
            config.update(realConfig)
        }
    }

    var allowEarthAlignment: Bool {
        didSet {
            var realConfig = config.config()
            realConfig.allowEarthAlignment = allowEarthAlignment
            config.update(realConfig)
        }
    }

    var useReferenceHorizonSmoothing: Bool {
        didSet {
            var realConfig = config.config()
            realConfig.useReferenceHorizonSmoothing = useReferenceHorizonSmoothing
            config.update(realConfig)
        }
    }

    var useGPUForMerge: Bool {
        didSet {
            var realConfig = config.config()
            realConfig.useGPUForMerge = useGPUForMerge
            config.update(realConfig)
            // Remembered for every other sequence too — see `UserPreferences.useGPUForMerge`.
            // Not written back when it already matches, which is the case when this change
            // was `applyUserPreferences` seeding the sequence from the preference.
            if userPreferences.useGPUForMerge != useGPUForMerge {
                userPreferences.useGPUForMerge = useGPUForMerge
            }
        }
    }

    var useGPUForSIFT: Bool {
        didSet {
            var realConfig = config.config()
            realConfig.useGPUForSIFT = useGPUForSIFT
            config.update(realConfig)
            // Remembered for every other sequence too — see `UserPreferences.useGPUForSIFT`.
            // Not written back when it already matches, which is the case when this change
            // was `applyUserPreferences` seeding the sequence from the preference.
            if userPreferences.useGPUForSIFT != useGPUForSIFT {
                userPreferences.useGPUForSIFT = useGPUForSIFT
            }
        }
    }

    var useGPUForAKAZE: Bool {
        didSet {
            var realConfig = config.config()
            realConfig.useGPUForAKAZE = useGPUForAKAZE
            config.update(realConfig)
            // Remembered for every other sequence too — see `UserPreferences.useGPUForAKAZE`.
            // Not written back when it already matches, which is the case when this change
            // was `applyUserPreferences` seeding the sequence from the preference.
            if userPreferences.useGPUForAKAZE != useGPUForAKAZE {
                userPreferences.useGPUForAKAZE = useGPUForAKAZE
            }
        }
    }

    /// `Config.cloudAwareMerge`: off unless the user asks for it.
    var cloudAwareMerge: Bool {
        didSet {
            var realConfig = config.config()
            realConfig.cloudAwareMerge = cloudAwareMerge
            config.update(realConfig)
        }
    }

    var referenceHorizonSmoothingMaxDistance: Int {
        didSet {
            var realConfig = config.config()
            realConfig.referenceHorizonSmoothingMaxDistance = referenceHorizonSmoothingMaxDistance
            config.update(realConfig)
        }
    }

    var useReferenceHorizonBrightnessRefinement: Bool {
        didSet {
            var realConfig = config.config()
            realConfig.useReferenceHorizonBrightnessRefinement = useReferenceHorizonBrightnessRefinement
            config.update(realConfig)
        }
    }

    var referenceHorizonBrightnessRefinementSearchRadius: Int {
        didSet {
            var realConfig = config.config()
            realConfig.referenceHorizonBrightnessRefinementSearchRadius = referenceHorizonBrightnessRefinementSearchRadius
            config.update(realConfig)
        }
    }

    var referenceHorizonBrightnessRefinementHistogramBuckets: Int {
        didSet {
            var realConfig = config.config()
            realConfig.referenceHorizonBrightnessRefinementHistogramBuckets = referenceHorizonBrightnessRefinementHistogramBuckets
            config.update(realConfig)
        }
    }

    var referenceHorizonNeighborhoodSize: Int {
        didSet {
            var realConfig = config.config()
            realConfig.referenceHorizonNeighborhoodSize = referenceHorizonNeighborhoodSize
            config.update(realConfig)
        }
    }

    var horizonSpikeRemovalEnabled: Bool {
        didSet {
            var realConfig = config.config()
            realConfig.horizonSpikeRemovalEnabled = horizonSpikeRemovalEnabled
            config.update(realConfig)
        }
    }

    var horizonSpikeMaxWidth: Int {
        didSet {
            var realConfig = config.config()
            realConfig.horizonSpikeMaxWidth = horizonSpikeMaxWidth
            config.update(realConfig)
        }
    }

    var horizonSpikeMaxDeviationFraction: Double {
        didSet {
            var realConfig = config.config()
            realConfig.horizonSpikeMaxDeviationFraction = horizonSpikeMaxDeviationFraction
            config.update(realConfig)
        }
    }

    var horizonSpikeWindowHalf: Int {
        didSet {
            var realConfig = config.config()
            realConfig.horizonSpikeWindowHalf = horizonSpikeWindowHalf
            config.update(realConfig)
        }
    }

    // MARK: - Horizon refinement tracking

    /// The record of the horizon refinement this sequence is owed, and the rules for changing it.
    ///
    /// StarCore's, not this view model's, so that the daemon the Kotlin client drives keeps the same
    /// record by the same rules; this holds the one for this window and does the parts that are
    /// the gui's own (the orange marks, the prompt, the modal).
    private var horizonRefinement = HorizonRefinementPlan()

    /// Whether there is horizon refinement work waiting — what enables the right panel's
    /// "Re-run Horizon Refinement" button, and what makes the next ordinary run pick the
    /// work up on its way past.
    ///
    /// Not just the interpolated frames between references: a reference painted next to
    /// another one has no frames in between to re-refine, and still has its own output to
    /// render again — and after "Later" has taken that output away, the record of having
    /// done so is the only thing left saying the frame is owed one.
    var hasPendingHorizonRefinement: Bool {
        horizonRefinement.hasPending(hasOutput: frameHasHorizonOutput)
    }

    /// A refinement is a run of its own, so it waits for the one that is going: what is pending stays pending, and the next run takes it on
    /// (`applyPendingHorizonRefinementToRun`), or the button does once the run has ended. It used to start alongside, which the daemon behind
    /// the desktop refuses (one run at a time), and the two clients did different things.
    nonisolated static func canRefineHorizonsNow(isProcessingFrames: Bool, hasPending: Bool) -> Bool {
        hasPending && !isProcessingFrames
    }

    var canRefineHorizonsNow: Bool {
        Self.canRefineHorizonsNow(isProcessingFrames: isProcessingFrames, hasPending: hasPendingHorizonRefinement)
    }


    /// Give back what a stopped run had claimed, so the user can run it again.
    ///
    /// Everything it claimed, including the frames it had already finished: there is no
    /// per-frame record of which merges completed, and redoing one costs a merge and
    /// changes nothing — `deleteMergeOutput` and the merge that follows land on the same
    /// output either way.
    private func returnInFlightHorizonRefinement() {
        guard let affected = horizonRefinement.returnInFlight() else { return }
        for i in affected where i < frames.count {
            frames[i].isPendingHorizonRefinement = true
        }
    }

    /// Called from HorizonPainterView after a reference horizon is saved.
    /// Recomputes the affected set and marks those frames orange.
    func recordReferenceHorizonUpdated(frameIndex: Int) {
        let change = horizonRefinement.recordReferenceUpdated(
          frameIndex: frameIndex,
          referenceIndices: referenceHorizonFrameIndices,
          frameCount: frames.count
        )
        // clear pending flag for frames that are no longer affected
        for i in change.noLongerPending where i < frames.count {
            frames[i].isPendingHorizonRefinement = false
        }
        // set pending flag for newly affected frames
        for i in change.nowPending where i < frames.count {
            frames[i].isPendingHorizonRefinement = true
        }
    }

    // MARK: - Horizon refinement confirmation

    /// Raises the "re-run the refinement now, or later?" alert, which `ImageSequenceView`
    /// attaches.
    var showHorizonRefinementPrompt = false

    /// The numbers that alert quotes.  Captured when it goes up rather than read live:
    /// answering it clears the two sets they are counted from.
    private(set) var horizonRefinementPromptFrameCount = 0
    private(set) var horizonRefinementPromptRenderCount = 0

    /// What the horizon painter calls after saving a reference with "apply to nearby
    /// frames" on: mark the affected frames, then *ask* whether to re-run now.
    ///
    /// This used to start the run itself, which put a span of frames back into the
    /// pipeline the instant the painter closed — before anything on screen said why, and
    /// often for one reference of several the user was about to paint.  Nothing is lost by
    /// saying later: `deferHorizonRefinement` takes away what the old horizon was baked
    /// into, and either the right panel's "Re-run Horizon Refinement" or the next ordinary
    /// run redoes it, over every reference painted by then.
    func promptToReprocessHorizons(forUpdatedReference frameIndex: Int) {
        recordReferenceHorizonUpdated(frameIndex: frameIndex)

        // No horizons to recompute and no output to render again — there is nothing to
        // ask about.  Run it anyway, which in this state only clears the tracking.
        guard let counts = horizonRefinement.promptCounts(hasOutput: frameHasHorizonOutput) else {
            reprocessHorizonsForUpdatedReferences()
            return
        }

        horizonRefinementPromptFrameCount = counts.frameCount
        horizonRefinementPromptRenderCount = counts.renderCount
        showHorizonRefinementPrompt = true
    }

    /// The alert's "Later": keep the work pending, but take away what the horizon the user
    /// has just corrected was already baked into.
    ///
    /// Saying later used to leave the sequence looking finished.  Every affected frame kept
    /// the render made with the old horizon, so "Render Video" stayed live over frames the
    /// user had just told star were wrong, and "Process Frames" stayed disabled because by
    /// the frame states nothing was left to do.  Deleting that output is what makes the
    /// state honest, and it is the same output the run would have deleted anyway — the only
    /// difference is that nothing is rendered to replace it yet.
    ///
    /// The stale merged horizon masks go too, and that is what makes "later" survive the
    /// app being closed: the sets below are only in memory, but a frame with no merged mask
    /// and no output is a frame every run already knows to redo, in this session or the
    /// next.  The cost is that a pending frame's overlay falls back to the raw detected
    /// line it was painted over — which is what that frame's horizon honestly is until the
    /// work runs, and it is drawn in pending orange either way.
    func deferHorizonRefinement() {
        let references = horizonRefinement.updatedReferences

        // Decided in one pass here rather than a hop per frame, for the reason spelled out
        // in `reprocessHorizonsForUpdatedReferences`: `existingImages` already knows, and
        // main-actor round trips in a loop are what made this slow.
        var frames: [FrameAirplaneRemover] = []
        var stripped = Set<Int>()
        for i in horizonRefinement.deferralFrameIndices {
            guard i < self.frames.count, let frame = self.frames[i].frame else { continue }
            frames.append(frame)
            if frameHasHorizonOutput(i) {
                stripped.insert(i)
                self.frames[i].existingImages.subtract(HorizonRefinementPlan.outputTypes)
            }
        }
        guard !frames.isEmpty else { return }
        horizonRefinement.markStripped(stripped)

        let strippedFrames = frames.filter { stripped.contains($0.frameIndex) }
        Task.detached(priority: .userInitiated) { [frames] in
            await HorizonRefinementEffects.strip(
              references: references,
              maskFrames: frames,
              outputFrames: strippedFrames
            )
            Log.i("horizon refinement deferred over \(frames.count) frames, "
                    + "\(stripped.count) of which lost their output")
        }

        // The frame overlays are deliberately left drawing the mask that has just been
        // deleted.  Refreshing them means a full-resolution mask load and scan per frame,
        // and what it would draw instead is the raw detected line the reference was painted
        // to correct.  The frames are marked orange as pending either way, and the run that
        // does the work refreshes them as it goes.
    }

    /// Whether frame `index` has output that a changed horizon went into.
    private func frameHasHorizonOutput(_ index: Int) -> Bool {
        guard index < frames.count else { return false }
        return !frames[index].existingImages.isDisjoint(with: HorizonRefinementPlan.outputTypes)
    }

    /// Fold pending horizon refinement into a run that is about to start, so that pressing
    /// "Process Frames" does it without the user having to know it was owed.
    ///
    /// Nothing here queues an operation: it takes away the artifacts the changed reference
    /// has made wrong — the stale merged horizon masks, the cached reference statistics, and
    /// any render still standing on them — and `FrameGraphBuilder` does the rest, since it
    /// builds a horizon merge for a frame whose mask is missing and a merge for a frame
    /// whose output is.  Awaited before the graph is built, because the build surveys the
    /// disk and would otherwise find all of it still there.
    ///
    /// Mostly a no-op after `deferHorizonRefinement`, which has already taken the same
    /// things away.  What it is really for is the pending work that has *not* been through
    /// that: a refinement run the user stopped part way, which gives its frames back with
    /// their output deleted and their masks — for the frames it never reached — still
    /// standing.
    ///
    /// - Parameter range: the frames this run will cover, or nil for the whole sequence.
    ///   Work outside it stays pending — a run over part of the sequence must not clear the
    ///   marks on frames it was never going to reach.
    private func applyPendingHorizonRefinementToRun(range: ClosedRange<Int>? = nil) async {
        guard let taken = horizonRefinement.take(range: range) else { return }

        Log.i("processing run is taking on \(taken.frames.count) of \(taken.pendingCount) frames "
                + "of pending horizon refinement")

        var maskFrames: [FrameAirplaneRemover] = []
        var outputFrames: [FrameAirplaneRemover] = []
        for i in taken.frames.sorted() {
            guard i < frames.count, let frame = frames[i].frame else { continue }
            maskFrames.append(frame)
            if frameHasHorizonOutput(i) {
                outputFrames.append(frame)
                frames[i].existingImages.subtract(HorizonRefinementPlan.outputTypes)
            }
            frames[i].isPendingHorizonRefinement = false
        }

        await HorizonRefinementEffects.strip(
          references: taken.referencesToClear,
          maskFrames: maskFrames,
          outputFrames: outputFrames
        )
    }

    /// The body of that alert: what each answer costs, in this sequence's numbers.
    var horizonRefinementPromptMessage: String {
        localized("ui.horizon_refinement_prompt_message",
                  horizonRefinementPromptFrameCount,
                  horizonRefinementPromptRenderCount)
    }

    /// Every frame that has a painted reference horizon, in frame order.
    private var referenceHorizonFrameIndices: [Int] {
        frames.indices
          .filter { frames[$0].existingImages.contains(.userHorizon) }
          .sorted()
    }

    /// Clears the reference-stats cache for updated frames, recomputes merged
    /// horizons for all affected frames, then clears the tracking state.
    /// If any affected frame (interpolated or reference) already has processed
    /// output (star/earth aligned images), its alignment is invalidated and it
    /// is re-queued for a full reprocess using the updated horizon.
    func reprocessHorizonsForUpdatedReferences() {
        guard isAvailable(.horizonRefinement) else { return }
        // Nothing is claimed while a run is going, so what is pending is still pending afterwards.
        guard !isProcessingFrames else {
            Log.i("horizon refinement waits for the run that is going")
            return
        }
        // Claims everything pending: the sets are emptied, so a reference painted while this
        // runs starts a fresh one, and a run that is stopped gives them back.  Frames a
        // previous "Later" already stripped need a merge just as much as the ones that still
        // have output, and nothing on disk says so any more.
        let claim = horizonRefinement.claimAll()
        let toProcess = claim.affected
        let toInvalidate = claim.references
        let toRestore = claim.stripped

        // What has to be redone is decided here, in one pass on the main actor, out of what
        // is already known: `existingImages` is the frame's own survey of what it has on
        // disk, kept current by the save callback `ImageAccessor` is built with, so no part
        // of this has to ask the disk anything.
        //
        // It used to be a `for await` loop that hopped to the main actor three or four
        // times per frame — read the frame, four `imageExists` calls, delete, write back
        // `existingImages` — and every one of those hops queued behind whatever the window
        // was drawing, which included the filmstrip redrawing itself in response to the
        // hop before.  That is where the minute or two before the operations appeared went.
        var refinementFrames: [FrameAirplaneRemover] = []
        var framesToMerge: [FrameAirplaneRemover] = []
        var mergeIndices: [Int] = []
        for i in toProcess.union(toInvalidate).union(toRestore).sorted() {
            guard i < frames.count, let frame = frames[i].frame else { continue }

            // Affected interpolated frames need their merged horizon recomputed
            // (unconditional variant — frames that previously only had a raw
            // .horizon mask get another attempt at producing a merged one).
            if toProcess.contains(i) { refinementFrames.append(frame) }

            // Re-queue any frame that already has final output, regardless of whether it
            // has alignment files: frames in gaps where alignment was skipped still have
            // auto-processed output and need their horizon re-composited.  A frame already
            // stripped by a "Later" counts too — its output is gone, which is exactly why
            // it is owed a render.
            if toRestore.contains(i) || frameHasHorizonOutput(i) {
                framesToMerge.append(frame)
                mergeIndices.append(i)
                frames[i].existingImages.subtract(HorizonRefinementPlan.outputTypes)
            } else {
                // Never processed: nothing to re-render, and the pipeline will use the new
                // horizon when it first reaches this frame.  Clear the orange now.
                frames[i].isPendingHorizonRefinement = false
            }
        }
        // Everything else keeps isPendingHorizonRefinement = true, so the filmstrip and
        // frame view show orange horizon lines until its merge completes.

        guard !refinementFrames.isEmpty || !framesToMerge.isEmpty else {
            horizonRefinement.finishClaim()
            return
        }

        // The steps this run takes are known now rather than guessed at: a row for a step
        // with no operations would sit at zero and read as stuck, and these rows are never
        // filtered — that needs a graph build to complete, and this kind of run completes
        // none.
        var steps: [OperationType] = []
        if !refinementFrames.isEmpty { steps.append(.mergedHorizon) }
        let rebuildsConsensus = HorizonConsensus.applies(to: config.config())
          && !(refinementFrames.isEmpty && framesToMerge.isEmpty)
        if rebuildsConsensus { steps.append(.horizonConsensus) }
        if !framesToMerge.isEmpty { steps.append(.merge) }
        let sequenceFrames = frames.compactMap(\.frame)

        // Raising the modal re-takes the progress baseline, so it is skipped while another
        // run is going — that run's bars would otherwise measure from the wrong place.
        let showsModal = !isProcessingFrames
        isProcessingFrames = true
        topViewModel?.menuBarOutcome.runStarted()
        if showsModal {
            startProcessingModal(
              steps: steps,
              status: localized("ui.horizon_refinement_preparing", framesToMerge.count)
            )
        }
        // Stopping bumps this, and the modal that is now up carries the Stop button.
        let capturedGeneration = processingGeneration
        // Reported below.  This is the wait the user sees between answering the prompt and
        // the first operation starting, and it used to be tens of seconds with nothing in
        // the log to say where they went — measured at 11-185s over 16-30 frames.
        let started = Date()

        // `mergeIndices` by value: captured as the variable, Swift 6.4 refuses to let the
        // main-actor task at the end read it ("sending 'mergeIndices' risks causing data
        // races"), though nothing changes it once the loop above is done.
        let stop = pendingStop
        pendingStop = nil
        Task.detached(priority: .userInitiated) { [self, mergeIndices] in
            // An earlier Stop has to have finished before the mark is read, or its cancel would drop this run.
            await stop?.value
            let cancelMark = await frameGraphBuilder.cancelMark
            // The only part that touches the disk: delete the output the old horizon went
            // into so each frame is re-composited with the new one.  Alignment output is
            // preserved.  The frames do not have to wait for each other to do it.
            await HorizonRefinementEffects.prepareRerun(references: toInvalidate, mergeFrames: framesToMerge)

            let stillRunning = await MainActor.run { () -> Bool in
                guard self.processingGeneration == capturedGeneration else { return false }
                // There are operations to count now, so the bars say it better.
                if showsModal { self.processingStatusText = nil }
                // a pause asked for while this was being worked out holds
                self.applyPauseToBuilder()
                return true
            }
            guard stillRunning else {
                Log.i("horizon refinement stopped before its operations were queued")
                return
            }

            Log.i("horizon refinement: \(refinementFrames.count) horizons and "
                    + "\(framesToMerge.count) merges to queue, "
                    + "\(String(format: "%.2f", -started.timeIntervalSinceNow))s to work out")

            await frameGraphBuilder.enqueueHorizonRefinement(
              refinementFrames: refinementFrames,
              mergeFrames: framesToMerge,
              sequenceFrames: sequenceFrames,
              refinementCompletion: { [weak self] frame in
                  guard let self else { return }
                  await MainActor.run {
                      let i = frame.frameIndex
                      if i < self.frames.count {
                          self.frames[i].refreshHorizonOverlay()
                          self.frames[i].refreshFrameHorizonOverlay()
                      }
                  }
              },
              errorClosure: { errorString in Log.e(errorString) },
              completion: { errors in
                Task { @MainActor in
                    self.horizonRefinementEnded(generation: capturedGeneration, errors: errors, mergeIndices: mergeIndices)
                }
              },
              cancelledClosure: {
                  Task { @MainActor in self.processingRunDropped(generation: capturedGeneration) }
              },
              cancelledSince: cancelMark,
              resumingPause: false)
        }
    }

    /// The operations of the run `generation` were dropped by a cancel before they were queued, so no completion is coming:
    /// leave the processing state, for this run only.  A cancelled run sets no menu bar outcome.
    func processingRunDropped(generation: Int) {
        guard processingGeneration == generation else { return }
        Log.i("processing run dropped by a cancel")
        leaveProcessingState(generation: generation)
        returnInFlightHorizonRefinement()
    }

    /// The end of a horizon refinement that ran: `errors` are the failures of its operations.  The pending marks are cleared
    /// either way; a failed frame is reported, not kept marked.
    func horizonRefinementEnded(generation: Int, errors: [String], mergeIndices: [Int]) {
        for i in mergeIndices where i < frames.count {
            frames[i].isPendingHorizonRefinement = false
        }
        Log.i("horizon refinement finished with \(errors.count) error(s)")
        // This run finished, so it keeps what it claimed.  Only a stopped one
        // gives it back, and a stopped one never reaches here — the completion
        // op is cancelled with the rest.
        horizonRefinement.finishClaim()
        endProcessingRun(generation: generation,
                         state: errors.isEmpty ? .done : .error(errors.joined(separator: "\n")),
                         wholeSequence: false)
    }

    public var alignmentMaxKeypoints: Int {
        didSet {
            var realConfig = config.config()
            realConfig.alignmentMaxKeypoints = alignmentMaxKeypoints
            config.update(realConfig)
        }
    }
    
    public var alignmentWriteDebugImages: Bool {
        didSet {
            var realConfig = config.config()
            realConfig.alignmentWriteDebugImages = alignmentWriteDebugImages
            config.update(realConfig)
        }
    }

    public var alignmentKeypointDetectionDivisor: Double {
        didSet {
            var realConfig = config.config()
            realConfig.alignmentKeypointDetectionDivisor = alignmentKeypointDetectionDivisor
            // Whether it came from the startup prompt or from Advanced settings, someone
            // picked this, so Config must not pick again underneath it.
            realConfig.keypointDivisorWasChosen = true
            config.update(realConfig)
        }
    }
    
    public var alignmentSkyHorizonExtension: Int {
        didSet {
            var realConfig = config.config()
            realConfig.alignmentSkyHorizonExtension = alignmentSkyHorizonExtension
            config.update(realConfig)
        }
    }
    
    public var alignmentBaseImageDilateSize: Int {
        didSet {
            var realConfig = config.config()
            realConfig.alignmentBaseImageDilateSize = alignmentBaseImageDilateSize
            config.update(realConfig)
        }
    }
    
    public var alignmentBaseImageThresholdValue: Int {
        didSet {
            var realConfig = config.config()
            realConfig.alignmentBaseImageThresholdValue = alignmentBaseImageThresholdValue
            config.update(realConfig)
        }
    }
    
    /// How much of this Mac star may use. Changing it reaches the run in progress through
    /// `ConfigManager.onUpdate` → `FrameGraphBuilder.update(from:)`, which moves every
    /// gate, the QoS of new work, the I/O policy, the memory budget and the queue width.
    var resourceProfile: ResourceProfile {
        didSet {
            var realConfig = config.config()
            if resourceProfile == .custom {
                // Open Custom pre-filled from the profile it was opened from.
                realConfig.resourceProfile = oldValue
                realConfig.makeCustom()
                customResources = realConfig.customResources
                numberOfFramesToProcessConcurrently = realConfig.numberOfFramesToProcessConcurrently
                memoryBudgetFraction = realConfig.maxMatMemoryFraction
                realConfig = config.config()
            }
            realConfig.resourceProfile = resourceProfile
            config.update(realConfig)
        }
    }

    /// The editable limits behind `.custom`.
    var customResources: CustomResourceLimits {
        didSet {
            var realConfig = config.config()
            realConfig.customResources = customResources
            config.update(realConfig)
        }
    }

    /// Custom's pipeline depth cap: the old "frames at once" number.
    var numberOfFramesToProcessConcurrently: Int {
        didSet {
            var realConfig = config.config()
            realConfig.numberOfFramesToProcessConcurrently = numberOfFramesToProcessConcurrently
            config.update(realConfig)
        }
    }

    /// Whether a run whose settings have changed since the artifacts on disk were built
    /// throws those artifacts away and builds them again.
    ///
    /// The answer to the confirmation the settings sheet puts up over a sequence that has
    /// already been processed.  Not a control anywhere: `updateSettingsAndProcess(reprocess:)`
    /// is the only thing that sets it, and it sets it from the button the user pressed.
    var reprocessOnSettingsChange: Bool {
        didSet {
            var realConfig = config.config()
            realConfig.reprocessOnSettingsChange = reprocessOnSettingsChange
            config.update(realConfig)
        }
    }

    var memoryBudgetFraction: Double {
        didSet {
            var realConfig = config.config()
            realConfig.maxMatMemoryFraction = memoryBudgetFraction
            config.update(realConfig)
        }
    }

    /// `Config.outputJPEGQuality`: nil writes the outputs at the input's quality, a number overrides it.
    var outputJPEGQuality: Int? {
        didSet {
            var realConfig = config.config()
            realConfig.outputJPEGQuality = outputJPEGQuality
            config.update(realConfig)
            // frames that have not written yet follow the slider too
            outputQualityOverride?.value = outputJPEGQuality
        }
    }
    /// The JPEG quality of the sequence's frames, nil while unknown or when they are not JPEGs (TIFF, PNG...).
    var sourceJPEGQuality: Int?
    /// Shared with the frames' image accessor; set when the sequence is opened.
    var outputQualityOverride: OutputJPEGQualityOverride?

    /// The slider is offered only when there is an input quality to start from, i.e. for JPEG frames.
    var showsOutputQuality: Bool { sourceJPEGQuality != nil }
    /// What the slider shows: the override, else the input's.
    var outputQualityValue: Int { outputJPEGQuality ?? sourceJPEGQuality ?? JPEGQuality.fallback }
    /// True while the outputs follow the input's quality (the note "Same as the input" is shown).
    var outputQualityMatchesInput: Bool { outputQualityValue == (sourceJPEGQuality ?? outputQualityValue) }

    /// Moving the slider. Landing on the input's own quality is no override at all.
    func setOutputQuality(_ quality: Int) {
        let clamped = min(max(quality, 1), 100)
        let new: Int? = clamped == sourceJPEGQuality ? nil : clamped
        if new != outputJPEGQuality { outputJPEGQuality = new }
    }

    /// The reset control: back to following the input.
    func resetOutputQuality() {
        if outputJPEGQuality != nil { outputJPEGQuality = nil }
    }

    var keypointMemoryMultiplier: Int {
        didSet {
            var realConfig = config.config()
            realConfig.keypointMemoryMultiplier = keypointMemoryMultiplier
            config.update(realConfig)
        }
    }

    /// 0 = no explicit cap; the limit then comes from the memory budget and the frame
    /// concurrency alone.  Use this rather than inflating keypointMemoryMultiplier,
    /// which also distorts every keypoint op's memory reservation.
    var maxConcurrentKeypointOps: Int {
        didSet {
            var realConfig = config.config()
            realConfig.maxConcurrentKeypointOps = maxConcurrentKeypointOps
            config.update(realConfig)
        }
    }

    /// How many megabytes of source frames a median merge keeps in memory before it streams them from scratch files instead
    /// (0 = never stream).  The desktop client has always offered it; the sheet now does too.
    var mergeStreamingThresholdMB: Int {
        didSet {
            var realConfig = config.config()
            realConfig.mergeStreamingThresholdMB = mergeStreamingThresholdMB
            config.update(realConfig)
        }
    }

    var outlierMemoryMultiplier: Int {
        didSet {
            var realConfig = config.config()
            realConfig.outlierMemoryMultiplier = outlierMemoryMultiplier
            config.update(realConfig)
        }
    }

    var mergeMemoryMultiplier: Int {
        didSet {
            var realConfig = config.config()
            realConfig.mergeMemoryMultiplier = mergeMemoryMultiplier
            config.update(realConfig)
        }
    }

    var horizonMemoryMultiplier: Int {
        didSet {
            var realConfig = config.config()
            realConfig.horizonMemoryMultiplier = horizonMemoryMultiplier
            config.update(realConfig)
        }
    }

    /// Least bytes to reserve for one horizon op, whatever the multiplier works out to.
    /// A horizon op's cost is mostly fixed rather than per pixel, so the multiplier alone
    /// under-reserves on small frames.  0 = no floor, multiplier only.
    var horizonReservationFloorMB: Int {
        didSet {
            var realConfig = config.config()
            realConfig.horizonReservationFloorMB = horizonReservationFloorMB
            config.update(realConfig)
        }
    }

    // the threshold used in goodPixels(thresholdFactor: )
    var pixelThreshold: Double = 1.2 {
        didSet {
            var realConfig = config.config()
            realConfig.pixelThreshold = pixelThreshold
            config.update(realConfig)
        }
    }
    
    // number of frames in the sequence we're processing
    var imageSequenceSize: Int = 0
    /// The sequence's file names in frame order: the output frames carry the same names, and a video is made from those.
    var sourceFilenames: [String] = []

    var shouldShowInitialInstructions: Bool = false

    /// Set when the sequence was last processed by another star version, until the user dismisses the banner.
    var versionWarning: String? = nil

    /// Nil when the versions match or either is unknown (desktop `versionMismatchWarning`).
    static func versionMismatchWarning(sessionVersion: String?, running: String = Config.latestVersion) -> String? {
        guard let sessionVersion, !sessionVersion.isEmpty, !running.isEmpty, sessionVersion != running else { return nil }
        return localized("ui.sequence_processed_with_other_version", sessionVersion, running)
    }

    var shouldShowProcessingSettings: Bool = false

    // MARK: - Settings changed over work already done

    /// The configuration as it was when the settings sheet was opened.
    ///
    /// The settings view is built for a sequence nothing has been done to, where every
    /// switch it offers affects only work still to come.  Over a sequence that is part way
    /// through, the same switch splits the sequence in two — some frames merged with earth
    /// alignment and some without — and the only way to say so is to know what the settings
    /// were before the user started changing them.
    ///
    /// Not the record `FrameGraphBuilder` keeps on disk, which would be the other candidate:
    /// that one is written only by a run that covers the whole sequence, so it is absent for
    /// exactly the half-finished sequences this is for, and absent again for every sequence
    /// processed before it existed.  A snapshot is always available and answers the narrower
    /// question the user is actually asking — "does what I just changed contradict what is
    /// already done?"
    var settingsSnapshot: Config? {
        didSet { recomputeStagesChangedInSettings() }
    }

    /// Which cached stages the settings changed in this settings session would invalidate.
    ///
    /// Empty when nothing output-affecting has moved.  `ArtifactInputs` is what draws that
    /// line, and it draws it in one place for every client: the concurrency and memory
    /// knobs change how the work is done rather than what comes out, so turning one of
    /// those does not raise a warning about frames that are already finished.
    ///
    /// Stored rather than computed, because it is derived from the *whole* `Config` and
    /// `ConfigManager` is not `@Observable`.  A computed property reading it would be
    /// recomputed only when something else happened to redraw the settings sheet — and the
    /// controls that change these settings are child views holding bindings, which the
    /// sheet's own body never reads.  So the warning would appear a keystroke late, or not
    /// at all.
    private(set) var stagesChangedInSettings: Set<ArtifactStage> = []

    /// Called from the `ConfigManager.onUpdate` hook that every setting's `didSet` goes
    /// through, so this is as current as the config is.
    private func recomputeStagesChangedInSettings() {
        guard let settingsSnapshot else {
            stagesChangedInSettings = []
            return
        }
        stagesChangedInSettings =
          ArtifactInputs.current(from: config.config())
            .staleStages(comparedTo: ArtifactInputs.current(from: settingsSnapshot))
    }

    /// Whether the settings sheet should be warning that this change contradicts work
    /// already done, and offering Update rather than Process Now.  The rule is
    /// `SettingsChangeState`'s; this is where the numbers it needs are.
    var settingsContradictFinishedWork: Bool {
        SettingsChangeState.contradictsFinishedWork(
          isProcessingFrames: isProcessingFrames,
          completeFrameCount: count(for: .complete),
          userModifiedFrameCount: count(for: .userModified),
          openedSequenceWasUntouched: progressWhenOpened?.isUntouched,
          changedStages: stagesChangedInSettings
        )
    }

    /// Start processing under settings that have just changed over work already done.
    ///
    /// `reprocess` is the answer to the confirmation: true throws away what the changed
    /// settings invalidated and builds it again, false keeps it and applies the new
    /// settings only to the frames that are left.
    ///
    /// A run already in progress is stopped and started again rather than left to finish.
    /// Its graph was planned — and its stale artifacts surveyed — under the settings as
    /// they were, so the operations still queued would go on skipping frames whose
    /// artifacts the change has just made wrong.  Only a fresh build re-surveys, and the
    /// wait is what keeps the new build's invalidation pass from deleting artifacts the
    /// old build's stragglers are still writing.
    func updateSettingsAndProcess(reprocess: Bool) {
        if refuseIfHorizonPainterUnsaved() { return }
        reprocessOnSettingsChange = reprocess

        guard isProcessingFrames else {
            processAll()
            return
        }
        cancelProcessing()
        drainsInProgress += 1
        Task {
            await frameGraphBuilder.cancelAllOperationsAndWait()
            self.drainsInProgress -= 1
            self.applyPauseToBuilder()
            self.processAll()
        }
    }

    /// Whether `ProcessingModalView` is up over the rest of the window.
    ///
    /// Only ever consulted together with `isProcessingFrames`, so a run that ends — for any
    /// reason, including one this view model does not hear about directly — takes the modal
    /// with it and nothing has to remember to close it.
    var processingModalShowing: Bool = false

    /// Whether the processing modal's thumbnail loops the finished frames (a click shows the
    /// newest one instead).  Kept here because the modal is rebuilt every time it comes back;
    /// not saved.
    var processingThumbnailShowsFlipbook = true

    /// Whether `SequenceProgressModalView` is up over the rest of the window.
    ///
    /// Raised by `ViewModel` on the paths that re-open a sequence from a config file it
    /// wrote earlier, and by nothing else: a sequence being set up for the first time gets
    /// the startup questionnaire instead, which asks the questions this panel reports the
    /// answers to.
    var sequenceProgressModalShowing: Bool = false

    /// How far a previous run had got when this sequence was opened, read off the artifacts
    /// it left behind.  `nil` until the survey at the end of `setup` finishes.
    ///
    /// A snapshot, as the name says: it is not refreshed as a run progresses, because the
    /// thing that reports a live run is `ProcessingModalView` and it measures operations.
    var progressWhenOpened: SequenceProgress?

    /// What `FrameGraphViewModel`'s counters read when the current run started.
    ///
    /// Those counters are cumulative for as long as a sequence is open, so this is what
    /// lets the modal's bars show the run in front of the user rather than every op since
    /// the sequence was loaded.  See `ProcessingSteps.progress(for:counts:since:)`.
    var processingStepBaseline: [OperationType: [OperationState: UInt]] = [:]

    /// The steps the current run will take, settled when it starts from the same
    /// configuration `FrameGraphBuilder` is about to read.
    var processingStepTypes: [OperationType] = []

    /// `FrameGraphViewModel.graphBuildsCompleted` when the current run started, so that the
    /// modal can tell "this step has nothing to do" from "the builder has not got to this
    /// step yet".  The two look the same in the counts, and only the first should hide a
    /// row.
    var processingBuildCount: Int = 0

    /// What the run is doing before it has any operations to count, shown in the modal's
    /// header in place of the frames-complete line.
    ///
    /// `nil` for a run whose work is known as soon as it starts, which is every run that
    /// builds a frame graph.  The horizon refinement re-run is the exception: it spends its
    /// first minute or two reading the frames on disk to find out what it has to redo, and
    /// during that the step rows have nothing in them and the frames-complete line still
    /// reads as the finished sequence it is about to take apart.
    var processingStatusText: String? = nil

    /// How fast each step is going, for the time left the modal and the menu-bar wand show.
    /// One tracker for both, replaced when a run starts so a previous run's samples are gone;
    /// a reference type that is fed, not state anything draws.
    @ObservationIgnored var stepRates = StepRateTracker()

    /// Bumped each run, so that a feed left over from the one before stops itself.
    @ObservationIgnored private var stepRateFeedGeneration = 0

    /// The steps the current run is taking and how far each has got: what the processing modal
    /// draws and the menu-bar wand summarises.
    var processingSteps: [ProcessingStepProgress] {
        // `alreadyDone` describes whichever graph was built last, so until this run's is
        // the one that was, it is the previous run's answer and belongs to nobody.  The
        // same number gates the filtering below for the same reason.
        let graphIsBuilt = processingHasPlan
        return ProcessingSteps.visible(
          ProcessingSteps.progress(
            for: processingStepTypes,
            counts: frameGraphViewModel.operations,
            since: processingStepBaseline,
            alreadyDone: graphIsBuilt ? frameGraphViewModel.alreadyDone : [:],
            units: graphIsBuilt ? frameGraphViewModel.units : [:]
          ),
          graphIsBuilt: graphIsBuilt
        )
    }

    /// Whether this run's operations have been built; until then every step reads as empty,
    /// which is "still planning", not "nothing to do".
    var processingHasPlan: Bool {
        frameGraphViewModel.graphBuildsCompleted > processingBuildCount
    }

    /// Feeds `stepRates` each time the counts change for as long as the run goes, so that an
    /// estimate exists when someone opens the menu-bar wand after working in another app, not
    /// only once a view that is on screen has watched for a few seconds.  Driven by
    /// observation of the counts, not by a timer: nothing runs between changes, and the chain
    /// ends with the run.
    private func feedStepRates(generation: Int) {
        guard generation == stepRateFeedGeneration, isProcessingFrames else { return }
        withObservationTracking {
            stepRates.observe(processingSteps)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.feedStepRates(generation: generation) }
        }
    }

    var shouldShowTrash: Bool = false

    var minimumClassificationSize: Int = 20
    var minimumClassificationSizeString = ""

    var classifyOnlyUnclassified: Bool = true

    var trashLevel: Double {
        didSet {
            Task { await constants.set(trashLevel: self.trashLevel) }
        }
    }

    var trashLevelString: String = ""
    
    var smallTrashMax: Int {
        didSet {
            Task { await constants.set(smallTrashMax: self.smallTrashMax) }
        }
    }

    var smallTrashMaxString: String = ""

    var numberOfFramesToProcess: Int = 1

    var reprocessingType: FrameReprocessingType = .none

    // total number of cv::Mat (MatWrapper*) objects currently in ram
    var totalMatInstances = 0
    // and their total size
    var totalMatBytes = 0
    
    convenience init(
      viewModel: ViewModel,
      withConfig jsonConfigFilename: String,
      closure: @escaping @Sendable (Int, Double) -> Void) async throws
    {
        Log.d("outlier_json_startup with \(jsonConfigFilename)")
        // first read config from json
        let config = try ConfigManager(configFilename: jsonConfigFilename)

        try await self.init(
          viewModel: viewModel,
          with: config,
          closure: closure
        )
    }
    
    convenience init(
      viewModel: ViewModel,
      withNewImageSequence imageSequenceDirname: String,
      and videoInfo: VideoInfo? = nil,
      frameSource: FrameSource? = nil,
      outputDir: String? = nil,
      closure: @Sendable @escaping (Int, Double) -> Void) async throws
    {
        let shouldWriteOutlierGroupFiles = true // XXX see what happens
        
        // XXX copied from star.swift
        var inputImageSequenceDirname = imageSequenceDirname 

        while inputImageSequenceDirname.hasSuffix("/") {
            // remove any trailing '/' chars,
            // otherwise our created output dir(s) will end up inside this dir,
            // not alongside it
            _ = inputImageSequenceDirname.removeLast()
        }

        if !inputImageSequenceDirname.hasPrefix("/") {
            let fullPath =
              FileManager.default.currentDirectoryPath + "/" +
              inputImageSequenceDirname
            inputImageSequenceDirname = fullPath
        }

        var filenamePaths = inputImageSequenceDirname.components(separatedBy: "/")
        var inputImageSequencePath: String = ""
        var inputImageSequenceName: String = ""
        if let lastElement = filenamePaths.last {
            filenamePaths.removeLast()
            inputImageSequencePath = filenamePaths.joined(separator: "/")
            if inputImageSequencePath.count == 0 { inputImageSequencePath = "/" }
            inputImageSequenceName = lastElement
        } else {
            inputImageSequencePath = "/"
            inputImageSequenceName = inputImageSequenceDirname
        }

        var config = Config(
          outputPath: outputDir ?? inputImageSequencePath,
          detectionType: UserPreferencesStore.shared.preferences.processingType ?? .strong,
          imageSequenceName: inputImageSequenceName,
          imageSequencePath: inputImageSequencePath,
          writeOutlierGroupFiles: shouldWriteOutlierGroupFiles,
          writeFramePreviewFiles: shouldWriteOutlierGroupFiles,
          writeFrameProcessedPreviewFiles: shouldWriteOutlierGroupFiles,
          writeFrameThumbnailFiles: shouldWriteOutlierGroupFiles
        )

        if let saved = Config.loadExisting(atJsonPath: config.jsonPath(named: "config.json")) {
            // Opening the folder again keeps its saved settings.
            config = Config.reopened(saved: saved, location: config)
            if let videoInfo {
                config.set(reopenedVideoInfo: videoInfo)
            }
        } else {
            if let videoInfo {
                config.set(videoInfo: videoInfo)
            }
            config.ignoreLowerPixels = 0
        }
        
        let configFilename = "config.json"
        
        let configManager = ConfigManager(configFilename: configFilename, config: config)

        try await self.init(
          viewModel: viewModel,
          with: configManager,
          frameSource: frameSource,
          closure: closure
        )

        if config.writeOutlierGroupFiles {
            mkdir(config.outlierOutputDirname)
        }
        self.interactionMode = .edit
        self.shouldShowInitialInstructions = true
        self.frameViewMode = .original
        if let videoInfo {
            self.frameRate = videoInfo.frameRate
            self.codec = videoInfo.codec
            if let encoder = videoInfo.encoder {
                self.encoder = encoder
            }
            self.pixelFormat = videoInfo.pixelFormat
            self.muxer = videoInfo.muxer
            self.hasAudio = videoInfo.hasAudio
        }
        
    }

    public func disable() {
        isDisabled = true
        // the handle stays, so `flushSaves` can wait for the frame being classified
        decisionTreeTask?.cancel()
        for task in previewTasks { task.cancel() }
        previewTasks = []
        sleepHold.release()
        // What is extracted stays, and the folder says it is not complete, so reopening carries on.
        extractionWatch?.cancel()
        extractionWatch = nil
        frameSource?.stop()
        matInstancesTask?.cancel()
        matInstancesTask = nil
        fastAdvanceTask?.cancel()
        fastAdvanceTask = nil
        // closing a playing sequence stops the video first, which starts a window update
        outlierWindowTask?.cancel()
    }
    
    deinit {
        // ViewModelReleaseTests holds this model weakly across the close path and asserts it deallocates.
        Log.i("DEINIT")
    }
    
    /// Keeps other star processes off this sequence while it is open; given up once it is closed and written out.
    @ObservationIgnored private(set) var sequenceClaim: SequenceClaim?

    private var matInstancesTask: Task<Void,Never>? = nil

    /// Set by `disable()`: the sequence is closed, and nothing more is started for it.
    @ObservationIgnored private var isDisabled = false

    /// The surveys that queue missing previews, cancelled by `disable()`.
    @ObservationIgnored private var previewTasks: [Task<Void, Never>] = []

    /// "Decision Tree, All Frames" while it runs.
    private(set) var isApplyingDecisionTree = false
    @ObservationIgnored private var decisionTreeTask: Task<Void, Never>?
    /// Which run `decisionTreeTask` is, so a replaced one does not put the flag down under its successor.
    @ObservationIgnored private var decisionTreeRun = 0

    /// Calls `pass` until the task is cancelled, `pause` throws, or `pass` says there is nothing left to report to.
    static func pollStatus(
      pause: @Sendable () async throws -> Void = { try await Task.sleep(nanoseconds: 2_000_000_000) },
      pass: () -> Bool) async
    {
        while !Task.isCancelled {
            guard pass() else { return }
            do { try await pause() } catch { return }
        }
    }

    /// Holds off system sleep while a run, a video render or a frame extraction is going, and not merely because a
    /// sequence is open.  Fed by the `didSet`s of `isProcessingFrames`, `isRenderingVideo`, `extractionProgress` and
    /// `extractionError`; `disable()` lets go of it.
    @ObservationIgnored private let sleepHold = WorkSleepHold(blocker: AppNapDisabler())
    
    convenience init(
      viewModel: ViewModel,
      with configManager: ConfigManager,
      frameSource: FrameSource? = nil,
      closure: @Sendable @escaping (Int, Double) -> Void
    ) async throws {
        let trashLevel = await constants.getTrashLevel()
        let smallTrashMax = await constants.getSmallTrashMax()

        var config = configManager.config()

        // before anything of the sequence's is written
        let claim = try viewModel.claimSequence(folder: config.tempOutputPath)

        // turn on previews if they're off as the gui needs them
        if !config.writeFramePreviewFiles {
            config.writeFramePreviewFiles = true
            configManager.update(config)
        }

        self.init(viewModel: viewModel, configManager: configManager,
                  trashLevel: trashLevel, smallTrashMax: smallTrashMax)
        self.sequenceClaim = claim

        // A sequence being re-opened has its config.json already, so it is listed before anything of it is loaded.  A new one has
        // none yet, and is listed when `openSequence` first writes it.
        viewModel.recordRecent(configManager)

        Log.d("loaded config \(config.imageSequenceDirname)")

        do {
            try await openSequence(configManager: configManager, config: config,
                                   frameSource: frameSource, closure: closure)
        } catch {
            claim.release()
            throw error
        }
    }

    /// The settings half of opening a sequence: every stored property from the config, and
    /// nothing read from disk.  Tests build a sequence model with no frames this way.
    init(
      viewModel: ViewModel?,
      configManager: ConfigManager,
      trashLevel: Double,
      smallTrashMax: Int
    ) {
        self.topViewModel = viewModel
        self.horizonSubmissionQuestion = viewModel?.horizonSubmissionQuestion
        self.horizonUploads = viewModel?.horizonUploads
        self.trashLevel = trashLevel
        self.smallTrashMax = smallTrashMax

        let config = configManager.config()

        if !config.cleanMethod.usesOutliers || config.intermediateDataDeleted {
            self.selectionMode = .none
        } 
        
        self.numberOfAlignedNeighborFrames = config.numberAlignedNeighborFrames
        self.numberStaticNeighborFrames = config.numberStaticNeighborFrames
        self.horizonDetectionEnabled = config.horizonDetectionEnabled
        self.numberOfNeighborFrames = config.numberFinalProcessingNeighborsNeeded
        self.cleanMethod = config.cleanMethod
        self.detectionType = config.detectionType
        self.pixelReplacementOverrides = config.pixelReplacementOverrides
        self.staticNeighborFrameOverrides = config.staticNeighborFrameOverrides
        self.cameraMotion = config.tripodHeadWasMoving ? .moving : .fixed
        self.numberOfFramesToProcessConcurrently = config.numberOfFramesToProcessConcurrently
        self.resourceProfile = config.resourceProfile
        self.customResources = config.customResources
        self.reprocessOnSettingsChange = config.reprocessOnSettingsChange
        self.renderVideoAfterProcessing = config.renderVideoAfterProcessing
        self.outputResolution = config.outputResolution
        self.workingFilesGone = config.intermediateDataDeleted
        self.memoryBudgetFraction = config.maxMatMemoryFraction
        self.keypointMemoryMultiplier = config.keypointMemoryMultiplier
        self.outputJPEGQuality = config.outputJPEGQuality
        self.maxConcurrentKeypointOps = config.maxConcurrentKeypointOps
        self.mergeStreamingThresholdMB = config.mergeStreamingThresholdMB
        self.outlierMemoryMultiplier = config.outlierMemoryMultiplier
        self.mergeMemoryMultiplier = config.mergeMemoryMultiplier
        self.horizonMemoryMultiplier = config.horizonMemoryMultiplier
        self.horizonReservationFloorMB = config.horizonReservationFloorMB
        self.pixelThreshold = config.pixelThreshold
        self.allowEarthAlignment = config.allowEarthAlignment
        self.useReferenceHorizonSmoothing = config.useReferenceHorizonSmoothing
        self.useGPUForMerge = config.useGPUForMerge
        self.useGPUForSIFT = config.useGPUForSIFT
        self.useGPUForAKAZE = config.useGPUForAKAZE
        self.cloudAwareMerge = config.cloudAwareMerge
        self.referenceHorizonSmoothingMaxDistance = config.referenceHorizonSmoothingMaxDistance
        self.useReferenceHorizonBrightnessRefinement = config.useReferenceHorizonBrightnessRefinement
        self.referenceHorizonBrightnessRefinementSearchRadius = config.referenceHorizonBrightnessRefinementSearchRadius
        self.referenceHorizonBrightnessRefinementHistogramBuckets = config.referenceHorizonBrightnessRefinementHistogramBuckets
        self.referenceHorizonNeighborhoodSize = config.referenceHorizonNeighborhoodSize
        self.horizonSpikeRemovalEnabled = config.horizonSpikeRemovalEnabled
        self.horizonSpikeMaxWidth = config.horizonSpikeMaxWidth
        self.horizonSpikeMaxDeviationFraction = config.horizonSpikeMaxDeviationFraction
        self.horizonSpikeWindowHalf = config.horizonSpikeWindowHalf

        self.alignmentMaxKeypoints = config.alignmentMaxKeypoints
        self.alignmentSkyHorizonExtension = config.alignmentSkyHorizonExtension
        self.alignmentBaseImageDilateSize = config.alignmentBaseImageDilateSize
        self.alignmentBaseImageThresholdValue = config.alignmentBaseImageThresholdValue
        //
        self.alignmentWriteDebugImages = config.alignmentWriteDebugImages
        self.alignmentKeypointDetectionDivisor = config.alignmentKeypointDetectionDivisor
        //
        
        self.config = configManager
        // before anything records this run's version in the sequence
        self.versionWarning = Self.versionMismatchWarning(sessionVersion: configManager.config().starVersion)

        let ignoreLowerPixels = config.ignoreLowerPixels 
        self.ignoreLowerPixels = CGFloat(ignoreLowerPixels) // XXX need to sync back the other dir
    }

    private func openSequence(
      configManager: ConfigManager,
      config: Config,
      frameSource: FrameSource?,
      closure: @Sendable @escaping (Int, Double) -> Void
    ) async throws {
        // The detection type the frames are processed with is read from this global, so it is this sequence's own
        // each time one is opened, not whatever the last one (or the preference) left in it.
        await constants.set(detectionType: config.detectionType)

        // Drop the previous sequence's keypoint sets. They are keyed by file path, so a
        // new sequence never hits them, and holding them would pin one entry per frame
        // per alignment type from every sequence opened this session.
        await keypointCache.clear()

        // The frames of a video that is still being extracted come from the source the import started; a folder is an image
        // sequence, or the frames of a video whose extraction was interrupted, which carries on.
        let source: FrameSource
        if let frameSource {
            source = frameSource
        } else {
            source = try await FrameSourceFactory.open(
              directory: "\(config.imageSequencePath)/\(config.imageSequenceDirname)",
              supportedImageFileTypes: config.supportedImageFileTypes)
        }
        self.frameSource = source
        let imageSequence = ImageSequence(source: source)

        Log.d("loaded image sequence")
        let imageInfo = try await imageSequence.getImageInfo()

        // still needed by the decision trees :(

        // most everything else uses the config for image sizes now
        var updatedConfig = self.config.config()
        updatedConfig.set(imageInfo: imageInfo)
        self.config.update(updatedConfig)
        // On disk now rather than when the queued write gets to it, and on Open Recent from here: loading every frame, below, is
        // what takes long.
        try self.config.save()
        topViewModel?.recordRecent(self.config)
        
        let callbacks = self.makeCallbacks()

        let sourceFilenames = await imageSequence.filenames
        self.sourceFilenames = sourceFilenames
        self.imageSequenceSize = sourceFilenames.count
        Log.d("loaded \(imageSequenceSize) images")
        self.set(numberOfFrames: imageSequenceSize)

        // Tell the run marker what is being worked on, so if the app is killed the next
        // launch can name the sequence and offer to resume it.  Done after the config has
        // had `set(imageInfo:)` applied above, so the dimensions are real.
        // Write failures are per-sequence, and the gui keeps one process across many. Without
        // this the "could not write output" warning fires once ever, so a failure on the
        // second sequence a user opens would be recorded silently.
        await OutputWriteFailures.shared.reset()
        await UnalignedFrames.shared.reset()
        GPUMergeRun.start()

        let markerConfig = self.config.config()
        await RunMarkerStore.shared.describe(
          sequenceName: markerConfig.imageSequenceDirname,
          sequencePath: markerConfig.imageSequencePath
        )
        await RunMarkerStore.shared.update(
          frameCount: imageSequenceSize,
          resumeConfigPath: markerConfig.jsonPath(named: "config.json"),
          imageWidth: markerConfig.imageWidth,
          imageHeight: markerConfig.imageHeight,
          imageBytesPerPixel: markerConfig.imageBytesPerPixel,
          gpuMergeEnabled: GPUCapability.mergeWillUseGPU(requested: markerConfig.useGPUForMerge)
        )
        
        Log.d("loaded imageInfo \(imageInfo)")

        // The Light profile asks for the weaker, background activity; read each time work begins.
        sleepHold.light = { configManager.config().resourceProfile == .light }
        
        self.matInstancesTask = Task { [weak self] in
            await ImageSequenceViewModel.pollStatus { [weak self] in
                guard let self else { return false }
                let instances = MatWrapper.totalInstances
                let bytes = MatWrapper.totalBytes
                if instances < Int.max {
                    self.totalMatInstances = Int(instances)
                }
                if bytes < Int.max {
                    self.totalMatBytes = Int(bytes)
                }
                return true
            }
        }

        // finish setup off the main thread
        do {
            try await Task {
                try await self.setup(
                  with: imageSequence,
                  and: callbacks,
                  configManager: configManager,
                  config: config,
                  closure: closure
                )
            }.value
        } catch {
            // This sequence will not be opened: stop what it had started.
            Log.e("startup error: \(error)")
            self.disable()
            throw error
        }
        // Frames that are still arriving: say which are there, and mark the ones that are not.
        self.startWatchingExtraction()
    }

    nonisolated private func setup(
      with imageSequence: ImageSequence,
      and callbacks: Callbacks,
      configManager: ConfigManager,
      config: Config,
      closure: @Sendable @escaping (Int, Double) -> Void
    ) async throws {
        Log.d("setup")

        var frameIndexToBaseNameMap: [Int: String] = [:]

        let filenames = await imageSequence.filenames
        
        for (frameIndex, filename) in filenames.enumerated() {
            frameIndexToBaseNameMap[frameIndex] = removePath(fromString: filename)
        }

        
        var accessor = ImageAccessor(
          config: config,
          imageSequence: imageSequence,
          frameIndexToBaseNameMap: frameIndexToBaseNameMap
        ) { [weak self] image, frameIndex, type, size in
            Task { @MainActor in
                Log.d("frame \(frameIndex) saved image of type \(type) at size \(size)")
                self?.frames[frameIndex].saved(image: image, ofType: type, atSize: size)
            }
        }
        accessor.horizonChangedClosure = { [weak self] frameIndex in
            Task { @MainActor in
                guard let self, frameIndex < self.frames.count else { return }
                self.frames[frameIndex].horizonLinesChanged()
            }
        }
        accessor.imageDeletedClosure = { [weak self] frameIndex, type, size in
            Task { @MainActor in
                self?.imageDeleted(frameIndex: frameIndex, type: type, size: size)
            }
        }
        // the frames' worker tasks take it, so it is not left mutable
        let imageAccessor = accessor
        let qualityOverrideBox = imageAccessor.outputQualityOverride
        let inputQuality = JPEGQuality.ofSequence(
          folder: filenames.first.map { ($0 as NSString).deletingLastPathComponent },
          firstFramePath: filenames.first)
        await MainActor.run {
            self.outputQualityOverride = qualityOverrideBox
            self.sourceJPEGQuality = inputQuality
        }


        let imageInfo = try await imageSequence.getImageInfo()


        
        await frameGraphBuilder.set(configManager: configManager)

        // Every setting's `didSet` ends in `config.update`, which runs this.  It is what
        // keeps `stagesChangedInSettings` — and so the settings sheet's warning and the
        // Update button — in step with a config nothing observes directly.
        await MainActor.run {
            configManager.onUpdate { [weak self] _ in
                Task { @MainActor in self?.recomputeStagesChangedInSettings() }
            }
        }

        let distributor = IndexDistributor(max: filenames.count)

        func nextIndex() async -> Int? {
            await distributor.nextIndex()
        }

        
        let maxParallelism = min(ProcessInfo.processInfo.activeProcessorCount, 8)

        let accumulator = FrameAccumulator()

        try await withThrowingTaskGroup(of: Void.self) { group in
            // Create fixed number of workers
            for _ in 0..<maxParallelism {
                group.addTask {
                    while true {
                        // Atomically fetch next index
                        let frameIndex: Int? = await nextIndex()
                        guard let frameIndex else { break }

                        let filename = filenames[frameIndex]
                        let basename = removePath(fromString: filename)

                        let frame = try await FrameAirplaneRemover(
                              with: configManager,
                              initialConfig: config,
                              width: imageInfo.imageWidth,
                              height: imageInfo.imageHeight,
                              componentsPerPixel: imageInfo.componentsPerPixel,
                              callbacks: callbacks,
                              imageSequence: imageSequence,
                              atIndex: frameIndex,
                              outputFilename: "\(config.outputPath)/\(config.basename)",
                              baseName: basename,
                              writeOutputFiles: true,
                              imageAccessor: imageAccessor
                            )

                        if let callback = callbacks.frameCheckClosure {
                            Task { @MainActor in
                                callback(frame)
                            }
                        }

                        let loadedCount = await accumulator.append(frame)

                        let update = Double(loadedCount) / Double(await self.imageSequenceSize)

                        Task { @MainActor in
                            self.frames[frameIndex].frame = frame
                            if abs(frameIndex - self.currentIndex) <= Self.outlierWindowRadius {
                                self.updateOutlierWindow()
                            }
                            closure(loadedCount, update)
                        }

                    }
                }
            }

            try await group.waitForAll()
        }

        let frames = await accumulator.allFrames()

        // doubly link them here
        await doublyLink(frames: frames)

        Log.d("done loading image sequence")

        // What a previous run left on disk, surveyed here rather than by whoever puts the
        // panel up, because this is the one place that certainly holds every frame: the
        // per-frame assignments above reach `self.frames` through a `Task { @MainActor }`
        // hop each, so a reader on the main actor cannot know they have all landed.
        //
        // Done for every sequence, including one being set up for the first time, where
        // nothing reads it — the whole survey is a few stats per frame, and a flag threaded
        // down here to skip it would cost more to keep honest than the work it saves.
        let (surveyConfig, homographyDatabase) = await MainActor.run {
            (configManager.config(), configManager.homographyDatabase)
        }
        let surveyed = await SequenceProgressSurvey.survey(
          frames: frames,
          config: surveyConfig,
          homographyDatabase: homographyDatabase
        )
        Log.i("opened with \(surveyed.framesComplete)/\(surveyed.frameCount) frames already written")
        // Assigned before this returns, rather than through a queued hop, so that whoever
        // decides to show the panel cannot get there first and find nothing to draw.
        await MainActor.run { self.progressWhenOpened = surveyed }

        Task { @MainActor in
            self.initialLoadInProgress = false
        }

        let separateFrames = await MainActor.run { self.frames }

        Task { @MainActor in
            for frame in frames {
                if frame.frameIndex == currentIndex {
                    switch await frame.cleanMethod {
                    case .automatic(let useOutliers): 
                        currentFrameHighLevelCleanMethod = .automatic
                        currentFrameAutoPreservationMode = useOutliers ? .yes : .no

                    case let method:
                        currentFrameHighLevelCleanMethod = HighLevelCleanMethod(method)
                        currentFrameAutoPreservationMode = .no
                    }
                }
            }
        }

        let survey = Task.detached(priority: .utility) { [separateFrames] in
            // make sure we have all previews for all existing original images
            for frameView in separateFrames {
                if Task.isCancelled { return }
                Log.d("frame \(frameView.frameIndex) checking for missing images")
                if let frame = await frameView.frame {
                    // Preview ops load a full-resolution image to downscale it, so they
                    // need a reservation like anything else. Without this the unit is 0
                    // and the .preview multiplier has nothing to multiply — three of them
                    // run concurrently on the preview queue, entirely ungated.
                    let previewUnit = await frame.configManager.config().workingFrameBytes
                    for mode in FrameViewMode.allCases {
                        if Task.isCancelled { return }
                        // nameForImage does not log; urlForImage warns for a type with no
                        // original-size file (.blobs), which is not an error here.
                        if imageAccessor.nameForImage(
                             frameIndex: frame.frameIndex, ofType: mode, atSize: .original
                           ) != nil,
                           imageAccessor.urlForImage(
                             frameIndex: frame.frameIndex,
                             ofType: mode,
                             atSize: .original
                           ) != nil,
                           frame.imageAccessor.urlForImage(
                             frameIndex: frame.frameIndex,
                             ofType: mode,
                             atSize: .preview
                           ) == nil
                        {
                            let op = PreviewOp(
                              frameView: frameView,
                              imageAccessor: frame.imageAccessor,
                              frameIndex: frame.frameIndex,
                              type: mode,
                              size: .preview,
                              rawImageBytes: previewUnit
                            ) { errorString in
                                Log.e("frame \(frame.frameIndex) unable to create preview: \(errorString)")
                            }
                            op.queuePriority = .veryLow
                            await frameGraphBuilder.add(operation: op)
                        }
                    }
                    if frame.imageAccessor.urlForImage(
                         frameIndex: frame.frameIndex,
                         ofType: .original,
                         atSize: .thumbnail
                       ) == nil
                    {
                        let op = PreviewOp(
                          frameView: frameView,
                          imageAccessor: frame.imageAccessor,
                          frameIndex: frame.frameIndex,
                          type: .original,
                          size: .thumbnail,
                          rawImageBytes: previewUnit
                        ) { errorString in
                            Log.e("frame \(frame.frameIndex) unable to create thumbnail: \(errorString)")
                        }
                        op.queuePriority = .veryLow
                        await frameGraphBuilder.add(operation: op)
                    }
                }
            }
            Log.d("done checking for missing images")
        }
        await MainActor.run { self.keepPreviewTask(survey) }
    }

    func makeCallbacks() -> Callbacks {
        var callbacks = Callbacks()

        callbacks.frameOutliersLoadedCallback = { [weak self] frameIndex, outliersLoaded in
            guard let self else { return }            
            Task { @MainActor [weak self] in
                self?.frames[frameIndex].outliersLoaded = outliersLoaded
            }
        }
        
        callbacks.frameStateChangeCallback = { [weak self] frame, newState in
            guard let self else { return }
            // Progress into the run marker, so a crash report can say how far the run got.
            // Outside the MainActor hop below because it does not touch view state.
            Task {
                await RunMarkerStore.shared.note(
                  phase: "\(newState)",
                  frameCompleted: newState == .complete ? frame.frameIndex : nil
                )
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let previousState = self.frames[frame.frameIndex].frameState
                self.frames[frame.frameIndex].frameState = newState

                switch newState {
                case .horizonDetected:
                    self.frames[frame.frameIndex].refreshHorizonOverlay()
                    self.frames[frame.frameIndex].refreshFrameHorizonOverlay()
                default:
                    if previousState == .mergingHorizon {
                        self.frames[frame.frameIndex].refreshHorizonOverlay()
                        self.frames[frame.frameIndex].refreshFrameHorizonOverlay()
                    } else if newState == .complete,
                              HorizonConsensus.applies(to: self.config.config())
                    {
                        // A moving sequence's horizon consensus is written after alignment,
                        // long after the merged mask the overlay was last read from, and it
                        // is what this frame was just composited with.
                        self.frames[frame.frameIndex].refreshHorizonOverlay()
                        self.frames[frame.frameIndex].refreshFrameHorizonOverlay()
                    }
                }

                for state in FrameProcessingState.allCases {
                    if state == newState { continue }
                    if var stateItems = self.frameStateMap[state] {
                        stateItems.remove(frame)
                        self.frameStateMap[state] = stateItems
                    }
                }
                if var set = self.frameStateMap[newState] {
                    set.insert(frame)
                    self.frameStateMap[newState] = set
                } else {
                    self.frameStateMap[newState] = [frame]
                }
            }
        }

        // called when we should check a frame
        callbacks.frameCheckClosure = { [weak self] newFrame in
            guard let self else { return }            
            //Log.d("frameCheckClosure for frame \(newFrame.frameIndex)")
            Task { @MainActor [weak self] in
                await self?.addToViewModel(frame: newFrame)
            }
        }
        
        // Every edit, not only leaving the frame: an edit on the frame the user was last on was otherwise never saved
        // when they closed the sequence from it.  (The daemon does this in `Session.frameEdited`.)
        callbacks.frameEditedCallback = { [weak self] frame in
            Task { @MainActor [weak self] in
                await self?.frameEdited(frame)
            }
        }

        callbacks.frameSavingStateChangeCallback = { [weak self] frame, oldState, newState in
            guard let self else { return }            
            Task { @MainActor [weak self] in
                self?.frameSaveQueue.frameSavingStateChanged(for: frame,
                                                             from: oldState,
                                                             to: newState)
            }
        }
        
        return callbacks
    }

    var numberOfFramesProcessingNow: Int {
        frameGraphViewModel.numberOfFramesProcessingNow
    }

    var windowTitle: String {
        let sequenceDirname = self.config.config().imageSequenceDirname
        return localized("ui.window_title", sequenceDirname)
    }
    
    var selectionColor: Color {
        switch self.selectionMode {
        case .remove:
            .red
        case .keep:
            .green
        case .shovel:
            .gray
        case .razor:
            .yellow
        case .trash:
            .pink
        case .removeFromTrash:
            .mint
        case .information:
            .blue
        case .multi:
            .purple      // XXX ???
        case .none:
            .black
        }
    }

    // enum for how we show each frame
    var frameViewMode = FrameViewMode.original {
        didSet {
            previousFrameViewMode = oldValue
        }
    }


    fileprivate var videoPlaybackTask: Task<Void,Never>?

    private let videoPrefetchLookahead = 30
    var videoPrefetchCache: [Int: NSImage] = [:]
    
    var outlierLoadingProgress: Double {
        if imageSequenceSize == 0 { return 0 }
        return Double(numberOfFramesWithOutliersLoaded)/Double(imageSequenceSize)
    }
    
    // currently selected index in the sequence
    var currentFrameView: FrameViewModel {
        if currentIndex < 0 { currentIndex = 0 }
        if currentIndex >= frames.count { currentIndex = frames.count - 1 }
        return frames[currentIndex]
    }

    var starAlignmentInfo: [[AlignmentWarpInfoCodable]] {
        var ret: [[AlignmentWarpInfoCodable]] = []

        for frame in frames {
            if let results = frame.frameObserver.starAlignmentResults {
                ret.append(results.neighborHomography)
            } else {
                ret.append([])
            }
        }
        return ret
    }

    var earthAlignmentInfo: [[AlignmentWarpInfoCodable]] {
        var ret: [[AlignmentWarpInfoCodable]] = []

        for frame in frames {
            if let results = frame.frameObserver.earthAlignmentResults {
                ret.append(results.neighborHomography)
            } else {
                ret.append([])
            }
        }
        return ret
    }
    
    var skyKeypointCounts: [Int] {
        var ret: [Int] = []
        for frame in frames {
            if let keypointCount = frame.frameObserver.numberOfSkyKeyPoints {
                ret.append(keypointCount)
            } else {
                ret.append(0)
            }
        }
        return ret
    }
    
    var earthKeypointCounts: [Int] {
        var ret: [Int] = []
        for frame in frames {
            if let keypointCount = frame.frameObserver.numberOfEarthKeyPoints {
                ret.append(keypointCount)
            } else {
                ret.append(0)
            }
        }
        return ret
    }
    
    var currentFrame: FrameAirplaneRemover? {
        if currentIndex >= 0,
           currentIndex < frames.count
        {
            return frames[currentIndex].frame
        }
        return nil
    }

    var loadingOutlierGroups: Bool {
        for frame in frames { if frame.loadingOutlierViews { return true } }
        return false
    }
    
    func set(numberOfFrames: Int) {
        self.frames = [FrameViewModel](count: numberOfFrames) {
            i in FrameViewModel(config, i)
        }
        for frame in frames {
            frame.sequence = self
            frame.onImageAvailabilityChange = { [weak self] added, removed in
                guard let self else { return }
                if removed { self.recomputeAvailableModes() } else { self.availableModes.formUnion(added) }
            }
        }
        recomputeAvailableModes()
        updateFullSizeLinesFrame()
    }

    /// The image types at least one frame has (or can produce): what the grid's mode picker offers.
    /// Kept up to date as frames report changes, so drawing the picker does not walk every frame (and
    /// stat a file per frame for the horizon mode) on every redraw.
    var availableModes: Set<FrameViewMode> = []

    /// A frame's image file was deleted (`ImageAccessor.imageDeletedClosure`): stop offering
    /// that type for the frame, and fall back to the original if the view mode lost its images.
    func imageDeleted(frameIndex: Int, type: FrameViewMode, size: ImageDisplaySize) {
        guard frameIndex >= 0, frameIndex < frames.count else { return }
        let frameView = frames[frameIndex]
        if let path = frameView.frame?.imageAccessor.nameForImage(
             frameIndex: frameIndex, ofType: type, atSize: size)
        {
            FrameImageLoader.shared.forget(path: path)
        }
        guard size == .original else { return }
        frameView.existingImages.remove(type)
        if currentIndex >= 0, currentIndex < frames.count {
            let current = frames[currentIndex]
            let mode = Self.viewMode(frameViewMode, whenFrameHas: { current.hasImage(type: $0) })
            if mode != frameViewMode { frameViewMode = mode }
        }
    }

    /// `mode` if the frame still has images of it, else `.original` (as clearing processing does).
    static func viewMode(_ mode: FrameViewMode, whenFrameHas has: (FrameViewMode) -> Bool) -> FrameViewMode {
        mode == .original || has(mode) ? mode : .original
    }

    func recomputeAvailableModes() {
        var modes = Set<FrameViewMode>()
        for frame in frames { modes.formUnion(frame.existingImages); modes.formUnion(frame.producibleImages) }
        availableModes = modes
    }

    func cancelProcessing() {
        processingGeneration += 1
        isProcessingFrames = false
        processingModalShowing = false
        processingStatusText = nil
        returnInFlightHorizonRefinement()
    }

    /// Stop the run: forget the frames still to come, and cancel the operations already on
    /// the queue.  What the Stop button under the frame does, and what the processing
    /// modal's Stop button does.
    func stopProcessing() {
        cancelProcessing()
        // Kept, so a Start that follows waits for this cancel to land and for the operations already running to end: a cancel
        // that arrived after the next build had entered would drop that build, and that build deletes artifacts the stopped
        // run may still be writing.
        let previous = pendingStop
        drainsInProgress += 1
        pendingStop = Task { [weak self] in
            await previous?.value
            await frameGraphBuilder.cancelAllOperationsAndWait()
            self?.drainsInProgress -= 1
            self?.applyPauseToBuilder()
        }
    }

    /// The cancel and drain `stopProcessing` issued, until a Start has waited for it.
    var pendingStop: Task<Void, Never>?

    /// Put the processing modal up for a run that is starting, unless the user has turned
    /// that off in Preferences.
    ///
    /// The baseline is taken whether or not the modal is shown, so that turning it off does
    /// not leave stale numbers behind for the next run that does show it.
    ///
    /// `steps` overrides the step list for a run that does not build a frame graph, which
    /// today means the horizon refinement re-run.  Rows are only filtered down to the ones
    /// with work once a graph build completes (`ProcessingSteps.visible`), and that run
    /// completes none — so it passes exactly the steps it is about to enqueue rather than
    /// the whole pipeline, which would otherwise sit at zero and read as stuck.
    private func startProcessingModal(steps: [OperationType]? = nil, status: String? = nil) {
        processingStepBaseline = frameGraphViewModel.operations
        processingBuildCount = frameGraphViewModel.graphBuildsCompleted
        processingStepTypes = steps ?? ProcessingSteps.types(for: config.config())
        processingStatusText = status
        // A new run is not paused, whatever the one it replaces was.
        isPaused = false
        stepRates = StepRateTracker()
        stepRateFeedGeneration += 1
        feedStepRates(generation: stepRateFeedGeneration)
        if userPreferences.showProcessingWindow ?? true {
            processingModalShowing = true
        }
    }

    /// Whether the startup horizon painter, or unsaved strokes on a static sequence, stand between the user and a run.
    /// Nothing is on disk yet in either case, so `StaticReferenceHorizon.repairFlag` cannot see it.
    nonisolated static func horizonPainterBlocksProcessing(painterShowing: Bool, mode: HorizonPainterMode,
                                               strokesStarted: Bool, tripodMoving: Bool) -> Bool {
        guard painterShowing else { return false }
        return mode == .startup || (strokesStarted && !tripodMoving)
    }

    var processingBlockedByHorizonPainter: Bool {
        Self.horizonPainterBlocksProcessing(painterShowing: isShowingHorizonPainter, mode: horizonPainterMode,
                                            strokesStarted: horizonPaintingStarted,
                                            tripodMoving: config.config().tripodHeadWasMoving)
    }

    /// Refuses a start while the painter holds an unsaved horizon: says so, starts nothing.
    private func refuseIfHorizonPainterUnsaved() -> Bool {
        guard processingBlockedByHorizonPainter else { return false }
        Log.w("processing refused: the horizon painter holds an unsaved horizon")
        report(error: localized("ui.horizon_painter_unsaved_blocks_processing"))
        return true
    }

    func processAll() {
        Log.d("processAll")
        if refuseIfHorizonPainterUnsaved() { return }
        // If the user has opted out of render prompts, start immediately.
        // Otherwise show the pre-processing "render after?" sheet, which
        // will call beginProcessing() once the user chooses.
        if userPreferences.skipRenderPromptAfterProcessing == true {
            autoRenderAfterProcessing = false
            preProcessingFlow.reset()
            beginProcessing()
        } else {
            preProcessingFlow.open()
            preProcessingRenderPromptShowing = true
        }
    }

    /// The re-open panel's "Finish Processing" button — and its "Start Processing", which
    /// is the same button over a sequence nothing has been done to yet.
    ///
    /// No render prompt first: the panel's checkbox has already answered it (see `ReopenedRunEnd`).
    ///
    /// The whole sequence rather than a range starting at the first unwritten frame: the frames
    /// that are not finished are not necessarily a contiguous tail — a user can reprocess
    /// any frame, and a stopped run leaves holes wherever its workers happened to be — and
    /// `FrameGraphBuilder` already builds no merge op for a frame whose output is written.
    /// Running the whole sequence *is* finishing it.
    func finishProcessingOpenedSequence() {
        if refuseIfHorizonPainterUnsaved() { return }
        sequenceProgressModalShowing = false
        enterEditMode()
        let end = ReopenedRunEnd.of(answer: renderVideoAfterProcessing,
                                    skipRenderPrompts: userPreferences.skipRenderPromptAfterProcessing == true)
        autoRenderAfterProcessing = end == .render
        if end == .render {
            preProcessingFlow.arm(initialRenderChoice)
        } else {
            preProcessingFlow.reset()
        }
        preProcessingRenderPromptShowing = false
        beginProcessing(askAboutRenderingWhenDone: end == .ask)
    }

    /// The re-open panel's "Render video when processing finishes" checkbox: kept in the sequence's config, as the answer to the
    /// pre-processing prompt is.  The video settings stay as they are.
    func setRenderVideoWhenProcessingFinishes(_ render: Bool) {
        recordRenderAnswer(render, choice: nil)
    }

    /// Pick up a run that stopped, from the "Restart Now" button on the alert that reported
    /// it (`ViewModel.restartAbandonedRun`).
    ///
    /// `beginProcessing()` rather than `processAll()`: `processAll` stops to ask whether to
    /// render the video afterwards, and a button that says it restarts the run now must not
    /// answer with another question.  Nothing is lost by skipping it —
    /// `handleProcessingDone()` asks the same thing at the end of the run, when there is a
    /// video to render.
    ///
    /// Like `finishProcessingOpenedSequence`, this runs the whole sequence: the frames left
    /// undone by a killed run are not a contiguous tail, and `FrameGraphBuilder` builds no
    /// work for a frame whose output is already written.
    func restartProcessing() {
        guard frames.first?.frame != nil else {
            // Reachable only if the sequence failed to load, since the caller awaits the
            // open before getting here.  Silence would look like a button that does nothing.
            Log.w("cannot restart processing: no frames loaded")
            return
        }
        if refuseIfHorizonPainterUnsaved() { return }
        sequenceProgressModalShowing = false
        enterEditMode()
        autoRenderAfterProcessing = false
        preProcessingFlow.reset()
        beginProcessing()
    }

    /// The re-open panel's "Render Video" button.
    func renderVideoForOpenedSequence() {
        sequenceProgressModalShowing = false
        enterEditMode()
        renderVideoSheetShowing = true
    }

    /// The re-open panel's "Settings" button: the processing settings sheet, in edit mode.
    func openSettingsForOpenedSequence() {
        sequenceProgressModalShowing = false
        enterEditMode()
        shouldShowProcessingSettings = true
    }

    /// The processing dialog's gear: the settings sheet over it.  `processingModalShowing`
    /// stays set, so closing the sheet leaves the dialog there for as long as the run goes.
    func openSettingsFromProcessingModal() {
        enterEditMode()
        shouldShowProcessingSettings = true
    }

    /// Move to the mode the panel's actions need, on the way out of it.
    ///
    /// A sequence re-opened from a config file starts in `.scrub`.  Edit mode is where the
    /// frames, the outlier tools and the progress panels are, which is where someone who just
    /// asked for a render, a run or the settings wants to be next.
    private func enterEditMode() {
        interactionMode = .edit
    }

    // Called by PreProcessingRenderPromptView once the user has chosen.
    // - autoRender: render video automatically after processing succeeds
    // - dontAskAgain: persist the don't-ask preference (suppresses both prompts going forward)
    func confirmStartProcessing(autoRender: Bool, dontAskAgain: Bool) {
        if refuseIfHorizonPainterUnsaved() {
            preProcessingRenderPromptShowing = false
            return
        }
        if dontAskAgain {
            userPreferences.skipRenderPromptAfterProcessing = true
        }
        autoRenderAfterProcessing = autoRender
        // Kept with the sequence, so that resuming it need not ask again.  Before the run starts, which takes the config as it is.
        recordRenderAnswer(autoRender, choice: autoRender ? preProcessingFlow.choice : nil)
        // An answer that is not a render at the end drops any choice held; one that is keeps what the options step chose.
        if autoRender {
            preProcessingFlow.finish()
        } else {
            preProcessingFlow.reset()
        }
        preProcessingRenderPromptShowing = false
        beginProcessing()
    }

    // The pre-processing prompt's Yes: the render options come next, and nothing starts yet.
    func chooseRenderOptions() {
        preProcessingFlow.yes()
    }

    // Cancel in the render options: back to the question, with nothing started.
    func cancelRenderOptions() {
        preProcessingFlow.cancelOptions()
    }

    // "Use These Settings": process, and render with `choice` when it is done.
    func confirmRenderOptions(_ choice: RenderChoice) {
        guard let start = preProcessingFlow.confirm(choice) else { return }
        confirmStartProcessing(autoRender: start.autoRender, dontAskAgain: start.dontAskAgain)
    }

    /// What the render options start from: the config's settings, settled on ones this ffmpeg has.
    var initialRenderChoice: RenderChoice { RenderChoice.settled(from: config.config()) }

    /// Write the answer to "render the video after processing?" into the sequence's config, with the settings chosen for it if any.
    private func recordRenderAnswer(_ render: Bool, choice: RenderChoice?) {
        var updated = config.config()
        updated.renderVideoAfterProcessing = render
        choice?.write(into: &updated)
        config.update(updated)
        renderVideoAfterProcessing = render
        outputResolution = updated.outputResolution
    }

    /// Write the settings a video is being rendered with into the sequence's config.  Not an answer to the question.
    func recordRenderSettings(_ choice: RenderChoice) {
        var updated = config.config()
        choice.write(into: &updated)
        config.update(updated)
        outputResolution = updated.outputResolution
    }

    /// `askAboutRenderingWhenDone` false ends a run that is not to render without the "render now?" question, whatever the preference says.
    private func beginProcessing(askAboutRenderingWhenDone: Bool = true) {
        Log.d("beginProcessing")
        if refuseIfHorizonPainterUnsaved() { return }
        // Starting while a run is in flight supersedes it, as processFrames does: the old run's
        // operations are cancelled and waited out before a new graph is built over the same frames.
        let supersedingARun = isProcessingFrames
        if supersedingARun { drainsInProgress += 1 }
        self.askAboutRenderingWhenDone = askAboutRenderingWhenDone
        // A run makes the working files a cleanup after a render deleted, so what needed them is back.
        if workingFilesGone {
            workingFilesGone = false
            var current = config.config()
            current.intermediateDataDeleted = false
            config.update(current)
        }
        // The run adopts whatever the settings now are, so this is the baseline the next
        // settings session compares against.  Until a run starts, a change the user made
        // and dismissed is still a change the frames on disk have not had.
        // A painted static reference sets its flag first, so the baseline does not read that
        // as a change.
        StaticReferenceHorizon.repairFlag(in: config)
        self.settingsSnapshot = config.config()
        self.isProcessingFrames = true
        self.topViewModel?.menuBarOutcome.runStarted()
        self.startProcessingModal()
        processingGeneration += 1
        let capturedGen = processingGeneration
        do {
            let stop = pendingStop
            pendingStop = nil
            Task {
                Log.d("beginProcessing")
                // an earlier Stop's cancel has to have landed, and its operations ended, before this build starts.
                await stop?.value
                // The drain happens even when there is nothing to build.
                if supersedingARun {
                    await frameGraphBuilder.cancelAllOperationsAndWait()
                    self.drainsInProgress -= 1
                    self.applyPauseToBuilder()
                }
                guard self.processingGeneration == capturedGen else { return }
                guard let frame = self.frames.first?.frame else {
                    Log.e("no frames")
                    self.leaveProcessingState(generation: capturedGen)
                    return
                }
                // Before the graph is built, which surveys the disk: a horizon reference
                // the user painted and put off applying is taken on by this run, so
                // pressing "Process Frames" is a way through it and not a way around it.
                await self.applyPendingHorizonRefinementToRun()
                // Read before the generation check: a Stop after the check cancels after this mark, so the build is dropped.
                let cancelMark = await frameGraphBuilder.cancelMark
                // Stopped or replaced while that was going: build nothing.  Otherwise a pause asked for meanwhile holds.
                guard self.processingGeneration == capturedGen else { return }
                self.applyPauseToBuilder()
                await self.process(
                  frame: frame,
                  closure: { processingState in
                    Log.d("beginProcessing")
                    Task { @MainActor in
                        self.endProcessingRun(generation: capturedGen, state: processingState, wholeSequence: true)
                    }
                }, cancelled: {
                    Task { @MainActor in self.processingRunDropped(generation: capturedGen) }
                }, cancelledSince: cancelMark)
            }
        }
    }

    /// Takes down the run state of a run that built nothing.  Nothing for one since replaced.
    private func leaveProcessingState(generation: Int) {
        guard processingGeneration == generation else { return }
        isProcessingFrames = false
        processingModalShowing = false
        processingStatusText = nil
    }

    /// How every processing run ends: over the whole sequence, over part of it, or a horizon refinement.
    ///
    /// Nothing happens for a run that was stopped or replaced, whose `generation` is no longer the current one: the run state
    /// is the newer run's (or `cancelProcessing`'s).  Only a `wholeSequence` run goes on to the video
    /// (`handleProcessingDone`); one over some of the frames does not ask about rendering.
    func endProcessingRun(generation: Int, state: SequenceProcessingState, wholeSequence: Bool) {
        guard processingGeneration == generation else { return }
        isProcessingFrames = false
        switch state {
        case .done:
            topViewModel?.menuBarOutcome.runEnded(.finished)
            if wholeSequence { handleProcessingDone() }
        case .error(let errorString):
            Log.e("Error: \(errorString)")
            topViewModel?.menuBarOutcome.runEnded(.failed)
            topViewModel?.report(error: errorString)
        default:
            break
        }
    }

    func handleProcessingDone() {
        Log.i("processing done: render after = \(autoRenderAfterProcessing), skip prompts = \(userPreferences.skipRenderPromptAfterProcessing == true)")
        if autoRenderAfterProcessing {
            // user already said yes in the pre-prompt — render directly
            autoRenderAfterProcessing = false
            renderVideoAutoChoice = preProcessingFlow.takeChoice()
            renderVideoAutoStart = true
            renderVideoSheetShowing = true
        } else if askAboutRenderingWhenDone && userPreferences.skipRenderPromptAfterProcessing != true {
            // user hasn't suppressed prompts — ask whether to render now
            postProcessingRenderPromptShowing = true
        }
        // otherwise: user has opted out of all render prompts, or said no to this video; do nothing
    }

    // Called by PostProcessingRenderPromptView when the user picks an option.
    // - autoStart: when true, the render begins immediately on the render sheet;
    //              when false, the render sheet shows its settings/preview view.
    func confirmRenderAfterProcessing(autoStart: Bool) {
        postProcessingRenderPromptShowing = false
        renderVideoAutoChoice = nil
        renderVideoAutoStart = autoStart
        renderVideoSheetShowing = true
    }

    func playFinalFrames() {
        postProcessingRenderPromptShowing = false
        frameViewMode = .final
        currentIndex = 0
        videoPlayMode = .forward
        if !videoPlaying {
            togglePlay()
        }
    }

    private nonisolated func process(
      frame: FrameAirplaneRemover,
      startIndex: Int = 0,
      endIndex: Int? = nil,      // will be last index of frames
      closure: @Sendable @escaping (SequenceProcessingState) -> Void,
      cancelled: @Sendable @escaping () -> Void = {},
      cancelledSince: Int? = nil
    ) async {
        Log.d("processAll")
        await frame.process(
          startIndex: startIndex,
          endIndex: endIndex,
          progressClosure: closure,
          cancelledClosure: cancelled,
          cancelledSince: cancelledSince,
          // the caller has set the builder's pause to the run's (`applyPauseToBuilder`)
          resumingPause: false
        )
    }
    
    /// Which rendered images this frame already has on disk.
    ///
    /// One `stat` per `FrameViewMode`, so sixteen per frame.  Kept off the main
    /// actor: it is pure filesystem I/O and only the assignment of the result
    /// needs the view model.  On a local disk this measured 0.112 ms a frame,
    /// which is 56 ms of main-thread blocking across a 500 frame sequence and
    /// considerably worse on a network volume.
    private nonisolated static func existingImages(
      for frame: FrameAirplaneRemover,
      imageExists: @escaping @Sendable (ImageAccessor, Int, FrameViewMode) -> Bool
    ) async -> Set<FrameViewMode> {
        let acc = frame.imageAccessor
        let frameIndex = frame.frameIndex
        return await Task.detached(priority: .utility) {
            var existing: Set<FrameViewMode> = []
            for type in FrameViewMode.allCases {
                if imageExists(acc, frameIndex, type) {
                    existing.insert(type)
                }
            }
            return existing
        }.value
    }

    func refresh(frame: FrameAirplaneRemover) async {
        //        Log.d("refreshing frame \(frame.frameIndex)")
        
        // load the view frames from the main image
        
        // look for saved versions of these

        // let outlierTask: Task<Void,Never>?

        let view = self.frames[frame.frameIndex]
        view.existingImages =
          await ImageSequenceViewModel.existingImages(for: frame, imageExists: view.imageExists)

        //Log.d("done refreshing frame \(frame.frameIndex)")
    }

    func append(frame: FrameAirplaneRemover) async {
      //Log.d("appending frame \(frame.frameIndex)")

        guard frame.frameIndex >= 0,
              frame.frameIndex < self.frames.count
        else {
            Log.w("cannot add frame with index \(frame.frameIndex) to array with \(self.frames.count) elements")
            return 
        }
        
        self.frames[frame.frameIndex].frame = frame
        if abs(frame.frameIndex - self.currentIndex) <= Self.outlierWindowRadius {
            updateOutlierWindow()
        }

        if self.initialLoadInProgress {
            var haveAll = true
            for frame in self.frames {
                if frame.frame == nil {
                    haveAll = false
                    break
                }
            }
            if haveAll {
                Log.d("WE HAVE THEM ALL")
//                await MainActor.run {
                    self.initialLoadInProgress = false
//                }
            }
        }
        //Log.d("set self.frames[\(frame.frameIndex)].frame")

        await refresh(frame: frame)
    }

    
    func frame(atIndex index: Int) -> FrameAirplaneRemover? {
        if index < 0 { return nil }
        if index >= frames.count { return nil }
        return frames[index].frame
    }
    
    func nextFrame() -> FrameViewModel {
        if isMultiSelecting {
            let sorted = sortedSelectedIndices
            if let pos = sorted.firstIndex(of: currentIndex) {
                currentIndex = sorted[(pos + 1) % sorted.count]
            }
        } else {
            if currentIndex < frames.count - 1 {
                currentIndex += 1
            }
        }
        Log.d("next frame returning frame from index \(currentIndex)")
        if let frame = frames[currentIndex].frame {
            Log.d("frame has index \(frame.frameIndex)")
        } else {
            Log.d("NO FRAME")
        }
        return frames[currentIndex]
    }

    func previousFrame() -> FrameViewModel {
        if isMultiSelecting {
            let sorted = sortedSelectedIndices
            if let pos = sorted.firstIndex(of: currentIndex) {
                let count = sorted.count
                currentIndex = sorted[(pos - 1 + count) % count]
            }
        } else {
            if currentIndex > 0 {
                currentIndex -= 1
            } else {
                currentIndex = 0
            }
        }
        return frames[currentIndex]
    }

    func shouldShowOutlierGroupTableWindow() -> Bool {
        let windows = NSApp.windows
        var show = true
        for window in windows {
            Log.d("window.title \(window.title) window.subtitle \(window.subtitle) ")
            if window.title.hasPrefix(OUTLIER_WINDOW_PREFIX) {
                window.makeKey()
                window.orderFrontRegardless()
                //window.objectWillChange.send()
                show = false
            }
        }
        return show
    }


    func addToViewModel(frame newFrame: FrameAirplaneRemover) async {
        //Log.d("addToViewModel(frame: \(newFrame.frameIndex))")

        if self.frameWidth != CGFloat(newFrame.width) ||
             self.frameHeight != CGFloat(newFrame.height)
        {
            // grab frame size from first frame
            self.frameWidth = CGFloat(newFrame.width)
            self.frameHeight = CGFloat(newFrame.height)
        }
        await self.append(frame: newFrame)
        
        // Log.d("addToViewModel self.frame \(self.frame)")
    }
//}

// methods used in image sequence view
//public extension ImageSequenceViewModel {
    func setAllCurrentFrameOutliers(to shouldRemove: Bool,
                                    renderImmediately: Bool = true)
    {
        let currentFrameView = self.currentFrameView
        setAllFrameOutliers(in: currentFrameView,
                            to: shouldRemove,
                            renderImmediately: renderImmediately)
    }


    func setUndecidedFrameOutliers(to shouldRemove: Bool,
                                   renderImmediately: Bool = true)
    {
        let currentFrameView = self.currentFrameView
        setUndecidedFrameOutliers(in: currentFrameView,
                                  to: shouldRemove,
                                  renderImmediately: renderImmediately)
    }
    
    func setUndecidedFrameOutliers(in frameView: FrameViewModel,
                                   to shouldRemove: Bool,
                                   renderImmediately: Bool = true)
    {
    //    let reason = RemoveReason.userSelected(shouldRemove)
        
        if let frame = frameView.frame {
            let includingTrash = shouldShowTrash
            // update the real actor in the background
            Task.detached(priority: .userInitiated) {
                await self.setAllAndSave(of: frame, renderImmediately: renderImmediately) {
                    _ = try await frame.userSelectUndecidedOutliers(toShouldRemove: shouldRemove,
                                                                    includingTrash: includingTrash)
                }
            }
        } else {
            Log.w("frame \(frameView.frameIndex) has no frame")
        }
    }
    
    func setAllFrameOutliers(in frameView: FrameViewModel,
                             to shouldRemove: Bool,
                             renderImmediately: Bool = true)
    {
        Log.d("setAllFrameOutliers in frame \(frameView.frameIndex) to should remove \(shouldRemove)")
        
        if let frame = frameView.frame {
            let includingTrash = shouldShowTrash
            // update the real actor in the background
            Task.detached {
                await self.setAllAndSave(of: frame, renderImmediately: renderImmediately) {
                    _ = try await frame.userSelectAllOutliers(toShouldRemove: shouldRemove,
                                                              includingTrash: includingTrash)
                }
            }
        } else {
            Log.w("frame \(frameView.frameIndex) has no frame")
        }
    }

    /// A "set all" edit of `frame`: make it, save the decisions, and render if asked. A failure is reported.
    private nonisolated func setAllAndSave(of frame: FrameAirplaneRemover,
                                            renderImmediately: Bool,
                                            _ select: @escaping @Sendable () async throws -> Void) async
    {
        await runOutlierEdit(frameIndex: frame.frameIndex, reportingTo: self) {
            try await select()
            // the frame's own save of the decisions only warns in the banner when it cannot write
            try await frame.saveOutliersRemoveReasons()
            if renderImmediately {
                // XXX make render here an option in settings
                try await self.render(frame: frame) {
                }
            }
        }
    }

    /// The razor tool on `frameView`: cuts the outliers at `bounds`, then drops the selection box, whether or not it worked.
    func razor(_ frameView: FrameViewModel, in bounds: BoundingBox) async {
        defer {
            selectionStart = nil
            selectionEnd = nil
        }
        guard let frame = frameView.frame else { return }
        let includingTrash = shouldShowTrash
        await runOutlierEdit(frameIndex: frame.frameIndex, reportingTo: self) {
            try await frame.applyRazor(in: bounds, includingTrash: includingTrash)
            await frameView.setOutlierGroups()
        }
    }

    func processSelectedFrames(with type: FrameReprocessingType) {
        guard isAvailable(.frameReprocess) else { return }
        let indices = isMultiSelecting ? sortedSelectedIndices : [currentIndex]
        guard let minIndex = indices.min(), let maxIndex = indices.max() else { return }
        // Only the frames that were selected are cleared: with frames 2 and 6 selected the run still spans 2...6, but
        // frame 4's decisions are not the user's to lose (the daemon resets exactly the indices it is sent).
        processFrames(from: minIndex, to: maxIndex,
                      performClean: type != .none,
                      overrideReprocessingType: type,
                      onlyClearing: indices)
    }

    /// Which frames of `range` a re-process clears: all of them, or only those the user selected.
    nonisolated static func framesToClear(in range: ClosedRange<Int>, selected: [Int]?) -> [Int] {
        guard let selected else { return Array(range) }
        let wanted = Set(selected)
        return range.filter { wanted.contains($0) }
    }

    /// The frames a run will actually touch, or nil if that is none of them.
    ///
    /// Callers are free to ask for more frames than the sequence has — the re-process
    /// panel's "process the next N frames" does exactly that from anywhere but the first
    /// frame, since N is capped against the length of the sequence rather than against what
    /// is left of it.  A run's range has to be clamped to the frames that exist before
    /// anything indexes into the array with it.
    nonisolated static func processingRange(
      from startIndex: Int,
      to endIndex: Int?,
      frameCount: Int
    ) -> ClosedRange<Int>? {
        guard frameCount > 0,
              startIndex >= 0,
              startIndex < frameCount
        else { return nil }

        let lastIndex = min(endIndex ?? frameCount - 1, frameCount - 1)
        guard startIndex <= lastIndex else { return nil }

        return startIndex...lastIndex
    }

    func processFrames(
      from startIndex: Int,
      to endIndex: Int? = nil,
      performClean: Bool = false,
      overrideReprocessingType: FrameReprocessingType? = nil,
      onlyClearing selectedFrames: [Int]? = nil
    ) {
        if refuseIfHorizonPainterUnsaved() { return }
        Log.d("processing frames from \(startIndex) to \(String(describing: endIndex))")
        //if isProcessingFrames { return }
        // A re-process asked for while a run is in flight (the menu items stay enabled) used to
        // start a second graph over the same frames: the old run's operations were still queued and
        // writing, and when EITHER run finished it cleared `isProcessingFrames`, dropping the modal
        // over a run that was still going. This run takes the next generation number so the old
        // run's completion is ignored, and waits for the old operations to stop before building.
        let supersedingARun = isProcessingFrames
        processingGeneration += 1
        let runGeneration = processingGeneration
        isProcessingFrames = true
        topViewModel?.menuBarOutcome.runStarted()
        startProcessingModal()
        let stop = pendingStop
        pendingStop = nil
        if supersedingARun { drainsInProgress += 1 }

        Log.d("processAllFrames start from \(startIndex) to \(String(describing: endIndex))")

        Task.detached(priority: .medium) { [self] in
            // an earlier Stop's cancel has to have landed, and its operations ended, before this build starts.
            await stop?.value
            if supersedingARun {
                await frameGraphBuilder.cancelAllOperationsAndWait()
                await MainActor.run {
                    self.drainsInProgress -= 1
                    self.applyPauseToBuilder()
                }
            }
            // The shared builder is pointed at THIS sequence's config as its run starts (idempotent:
            // it registers its callback once per manager), so a sequence that was loaded and then
            // cancelled, or one that is only being looked at, has not taken it over.
            await frameGraphBuilder.set(configManager: self.config)
            let frameCount = await self.frames.count
            guard let range = Self.processingRange(from: startIndex,
                                                   to: endIndex,
                                                   frameCount: frameCount)
            else {
                Log.e("cannot process frames \(startIndex) to \(endIndex ?? frameCount-1) of \(frameCount)")
                await MainActor.run { self.cancelProcessing() }
                return
            }
            let lastIndex = range.upperBound
            // The clamp only ever narrows the range a caller asked for, so a nil endIndex —
            // which the processor reads as "to the end of the sequence" — stays nil.
            let clampedEndIndex = endIndex == nil ? nil : lastIndex

            // Before the graph is built, which surveys the disk — and over this run's own
            // range only, so a reference whose span reaches past it stays pending for the
            // frames this run will not touch.
            await self.applyPendingHorizonRefinementToRun(range: range)

            let reprocessingType: FrameReprocessingType
            if let override = overrideReprocessingType {
                reprocessingType = override
            } else {
                reprocessingType = await self.reprocessingType
            }
            Log.d("processAllFrames 1")

            if performClean {
                for i in Self.framesToClear(in: range, selected: selectedFrames) {
                    if let frame = await frames[i].frame {
                        // What each type throws away is StarCore's, shared with the daemon
                        // behind the Kotlin client; the view has only its own state to refresh.
                        await frame.resetForReprocessing(reprocessingType)
                        switch reprocessingType {
                        case .everything, .alignment, .outliers:
                            await self.refreshAfterClearingProcessing(of: frame)
                        case .none, .allHorizons, .horizons:
                            break
                        }
                    }
                }
            }

            // A start or Stop that landed while this run was still before its build (the drain
            // above has nothing to wait for then) bumped the generation: this run must not build
            // a graph over its range, or it would finish frames the newer run (or the Stop) meant
            // to leave alone. The newer run, or cancelProcessing, owns the run state.
            // Read before that check: a Stop after it cancels after this mark, so the build is dropped.
            let cancelMark = await frameGraphBuilder.cancelMark
            let stillCurrent = await MainActor.run { () -> Bool in
                guard self.processingGeneration == runGeneration else { return false }
                // a pause asked for while this run was being prepared holds
                self.applyPauseToBuilder()
                return true
            }
            guard stillCurrent else {
                Log.d("processFrames run \(runGeneration) superseded or stopped before its build; not building")
                return
            }

            if let frame = await frames.first?.frame {
                await self.process(
                  frame: frame,
                  startIndex: startIndex,
                  endIndex: clampedEndIndex,
                  closure: { processingState in
                    Task { @MainActor in
                        // only the current run's end ends the run state: a superseded run finishing
                        // (or being cancelled) must not clear it under the one that replaced it
                        self.endProcessingRun(generation: runGeneration, state: processingState, wholeSequence: false)
                    }
                }, cancelled: {
                    Task { @MainActor in self.processingRunDropped(generation: runGeneration) }
                }, cancelledSince: cancelMark)
            } else {
                Log.e("no frames")
                await self.leaveProcessingState(generation: runGeneration)
            }
        }
    }

    func clearProcessing(from startIndex: Int, to endIndex: Int) async throws {
        Log.d("clearing processing from \(startIndex) to \(endIndex)")
        for index in startIndex...endIndex {
            if index < frames.count,
               let frame = frames[index].frame
            {
                try await clearProcessing(of: frame)
            }
        }
        Log.d("done clearing processing from \(startIndex) to \(endIndex)")
    }    

    func clearProcessing(of frame: FrameAirplaneRemover) async throws {
        await frame.clearProcessing(deleting: self.reprocessingType)
        await refreshAfterClearingProcessing(of: frame)
    }

    /// Bring the views up to date with a frame whose processing was just cleared.
    func refreshAfterClearingProcessing(of frame: FrameAirplaneRemover) async {
        await Task.detached(priority: .userInitiated) { // do we need this detached task?
            let frameToClear = frame

            Task { @MainActor in
                self.frameViewMode = .original
            }

            var existingImages: Set<FrameViewMode> = []
            for type in FrameViewMode.allCases {
                if frame.imageAccessor.imageExists(
                     frameIndex: frame.frameIndex,
                     ofType: type,
                     atSize: .original
                   )
                {
                    existingImages.insert(type)
                }
            }

            Task { @MainActor in
                self.frames[frame.frameIndex].existingImages = existingImages
            }

            Task { @MainActor in
                let frameView = self.frames[frameToClear.frameIndex]
                frameView.dropOverlayImages()
                frameView.dropOutlierViews()
            }
        }.value
    }
    
    /// True, having said why, when a frame may not be processed again now: a run is working on the frames, or the working
    /// files were deleted after a render.  Asked before anything is deleted.
    private func refuseIfFrameCannotBeReprocessed() -> Bool {
        if isProcessingFrames {
            report(error: localized("ui.processing_run_going_stop_or_wait"))
            return true
        }
        guard isAvailable(.frameReprocess) else {
            report(error: localized("ui.working_files_deleted_after_rendering"))
            return true
        }
        return false
    }

    /// "Re-process This Frame": deletes what the current frame has and finds its outliers again.
    func reprocessCurrentFrameFromStart() async {
        guard let frame = currentFrame else {
            // XXX probably should do something here
            return
        }
        // asked before anything is deleted: the refusal in findOutliersAndRender comes too late for the files
        if refuseIfHorizonPainterUnsaved() || refuseIfFrameCannotBeReprocessed() { return }
        await frame.startOver(deleting: reprocessingType)
        frameViewMode = .original
        frames[frame.frameIndex].existingImages = [.original]
        // re-find them
        findOutliersAndRender(frame: frame)
    }

    // used to re-process a particular frame 
    func findOutliersAndRender(frame: FrameAirplaneRemover) {
        if refuseIfHorizonPainterUnsaved() || refuseIfFrameCannotBeReprocessed() { return }
        // XXX
        let frameView = self.frames[frame.frameIndex]
        frameView.dropOutlierViews()
            //frameView.loadingOutliersViews = true
        Task.detached(priority: .userInitiated) { [self] in
            do {
                // a saved file that cannot be read throws here: finding again would write over it
                try await frame.loadOutliers(loadOnly: true)
                await frame.initializeEmptyOutlierGroups()
                try await frame.findOutliers()

                // XXX set state
                await frame.set(state: .secondClassification)
                
                await frame.applyDecisionTreeToAllOutliers()
                
                try await self.render(frame: frame, now: true) {
                    Task {
                        await frameView.setOutlierGroups()
                    }
                }
            } catch {
                Log.e("error finding outliers for frame \(frame.frameIndex): \(error)")
                await self.report(error: localized("ui.error_processing_frame", frame.frameIndex, error))
            }
        }
    }
    
    func render(frame: FrameAirplaneRemover,
                now saveNow: Bool = false,
                ever saveEver: Bool = true,
                closure: (@Sendable () async -> Void)? = nil) async throws
    {
        if saveNow {
            try await self.frameSaveQueue.saveNow(frame: frame) {
                await closure?()
            }
        } else if saveEver {
            await self.frameSaveQueue.readyToSave(frame: frame) {
                await closure?()
            }
        }
    }

    /// Write `frame`'s finished image now, not after the save queue's wait, and show it again.
    func renderAtOnce(frame: FrameAirplaneRemover,
                      then: (@Sendable () async -> Void)? = nil) async throws
    {
        try await render(frame: frame, now: true) {
            await self.refresh(frame: frame)
            await then?()
        }
    }

    // next frame entry point
    func transition(numberOfFrames: Int) {
        if isMultiSelecting {
            let sorted = sortedSelectedIndices
            guard let pos = sorted.firstIndex(of: currentIndex) else { return }
            let count = sorted.count
            let newPos = ((pos + numberOfFrames) % count + count) % count
            self.currentIndex = sorted[newPos]
        } else {
            var newIndex = self.currentIndex + numberOfFrames
            if newIndex < 0 { newIndex = 0 }
            if newIndex >= self.frames.count {
                newIndex = self.frames.count-1
            }
            self.currentIndex = newIndex
        }
    }

    /// Whether fast advancement passes over a frame with these outlier counts, or nil when they are not known yet (the frame's outliers
    /// are still on disk).
    nonisolated static func skipsFrame(_ type: FastAdvancementType,
                                       positive: Int?, negative: Int?, undecided: Int?,
                                       viewCount: Int?) -> Bool?
    {
        switch type {
        case .normal:
            return false
        case .skipEmpties:
            if let positive, let negative, let undecided { return positive + negative + undecided == 0 }
            return viewCount.map { $0 == 0 }
        case .toNextPositive:
            return positive.map { $0 == 0 }
        case .toNextNegative:
            return negative.map { $0 == 0 }
        case .toNextUnknown:
            return undecided.map { $0 == 0 }
        }
    }

    /// Frames within this many of the current one (and the grid selection) hold their full outlier
    /// groups; they are released only outside `OutlierMemoryWindow.keepRadius`.
    nonisolated static let outlierWindowRadius = OutlierMemoryWindow.radius

    @ObservationIgnored var outlierWindowTask: Task<Void, Never>?

    /// Frames whose groups something is working with now, and how many times over (see `holdOutliers`).
    @ObservationIgnored private var outlierUses: [Int: Int] = [:]

    /// How many window updates have been started (read by the tests).
    @ObservationIgnored private(set) var outlierWindowUpdates = 0

    /// The running fast-advancement scan, if any (see `transition(until:forwards:)`).
    @ObservationIgnored private var fastAdvanceTask: Task<Void, Never>?

    /// The frames that should hold full outlier groups now.
    var outlierWindowIndices: Set<Int> {
        guard !frames.isEmpty else { return [] }
        let lo = max(0, currentIndex - Self.outlierWindowRadius)
        let hi = min(frames.count - 1, currentIndex + Self.outlierWindowRadius)
        var wanted = lo <= hi ? Set(lo...hi) : []
        wanted.formUnion(selectedFrameIndices.filter { $0 >= 0 && $0 < frames.count })
        return wanted
    }

    /// Keep the outlier groups of `index` in memory until `endHoldingOutliers`, wherever the user browses to.
    func holdOutliers(of index: Int) {
        outlierUses[index, default: 0] += 1
        frames[index].frame?.setHoldsOutlierGroups(true)
    }

    func endHoldingOutliers(of index: Int) {
        guard let uses = outlierUses[index] else { return }
        outlierUses[index] = uses > 1 ? uses - 1 : nil
        if uses == 1, frames.indices.contains(index) { frames[index].frame?.setHoldsOutlierGroups(isInOutlierWindow(index)) }
    }

    /// Whether the window, or the selection, keeps the groups of `index`.
    private func isInOutlierWindow(_ index: Int) -> Bool {
        abs(index - currentIndex) <= Self.outlierWindowRadius + 1 || selectedFrameIndices.contains(index)
    }

    /// Load full groups for the frames in the window, nearest first, and release those well outside it
    /// (a frame with an unsaved edit refuses to release). One task at a time, so quick moves don't interleave.
    /// Nothing while the video plays, which draws no outliers: `stopVideo` catches the window up.
    func updateOutlierWindow() {
        guard !videoPlaying else { return }
        outlierWindowUpdates += 1
        outlierWindowTask?.cancel()
        let previous = outlierWindowTask
        let center = currentIndex
        // said at once, not in the task: a run releases groups no client holds
        for (index, view) in frames.enumerated() {
            view.frame?.setHoldsOutlierGroups(isInOutlierWindow(index) || outlierUses[index] != nil)
        }
        outlierWindowTask = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            let wanted = self.outlierWindowIndices
            for index in wanted.sorted(by: { abs($0 - center) < abs($1 - center) }) {
                if Task.isCancelled { return }
                let view = self.frames[index]
                guard view.frame != nil else { continue }
                if await view.frame?.getOutlierGroups() == nil || view.outlierViews == nil {
                    do {
                        try await view.loadFullOutliers()
                        self.outlierLoadSucceeded()
                    } catch {
                        self.reportOutlierLoadFailure(frameIndex: index, error: error)
                    }
                }
            }
            let keep = self.currentIndex
            let keepRadius = OutlierMemoryWindow.keepRadius
            for (index, view) in self.frames.enumerated() {
                if Task.isCancelled { return }
                if abs(index - keep) <= keepRadius || self.selectedFrameIndices.contains(index)
                     || self.outlierUses[index] != nil { continue }
                await view.unloadFullOutliers()
            }
        }
    }

    /// Recompute a frame's decision counts from its groups and write them straight onto the
    /// frame view model's own observer (the one the status view reads), without going through
    /// the frame's weak `observer` link.
    @MainActor
    func refreshDecisionCounts(frameIndex: Int) async {
        guard frameIndex >= 0, frameIndex < frames.count else { return }
        let view = frames[frameIndex]
        guard let frame = view.frame else { return }
        await frame.set(observer: view.frameObserver)
        guard let counts = await frame.decisionCounts() else { return }
        view.frameObserver.set(numberOfPositiveOutliers: counts.positive)
        view.frameObserver.set(numberOfNegativeOutliers: counts.negative)
        view.frameObserver.set(numberOfUndecidedOutliers: counts.undecided)
        view.frameObserver.set(numberOfTrashOutliers: counts.trash)
    }

    /// Load a frame's outliers from disk and count its decisions the way the daemon's frame info does, so that fast advancement can
    /// tell whether to pass over it.  A frame with no outliers on disk stays unknown.
    private func loadOutlierCounts(of frameView: FrameViewModel) async {
        guard let frame = frameView.frame else { return }
        if await frame.getOutlierGroups() == nil {
            // the stored summary answers without loading groups; a sequence without one is loaded
            // once, which writes it, and released again
            await frame.loadOutlierCountsFromSummary()
            return
        }
        guard let groups = await frame.getOutlierGroups() else { return }
        var positive = 0, negative = 0, undecided = 0
        for group in await groups.members.values {
            switch await group.shouldRemove() {
            case .some(.userSelected(true)): positive += 1
            case .some(.fromClassifier(let score)) where score > 0: positive += 1
            case .some(.userSelected(false)): negative += 1
            case .some(.fromClassifier(let score)) where score <= 0: negative += 1
            default: undecided += 1
            }
        }
        frameView.frameObserver.set(numberOfPositiveOutliers: positive)
        frameView.frameObserver.set(numberOfNegativeOutliers: negative)
        frameView.frameObserver.set(numberOfUndecidedOutliers: undecided)
    }

    /// Walk from `start` towards one end and return the first frame `skips` does not pass over, or the last frame reached when the
    /// end comes first (nil when that is `start` itself).  Returns nil, having moved nothing, as soon as `stillWanted` is false
    /// before or after a `skips` call.  A loop, so a long run of skipped frames grows no stack.
    nonisolated static func fastAdvanceStop(from start: Int, forwards: Bool, frameCount: Int,
                                            skips: @Sendable (Int) async -> Bool,
                                            stillWanted: @Sendable () async -> Bool) async -> Int?
    {
        var index = start
        while true {
            let next = forwards ? index + 1 : index - 1
            if next < 0 || next >= frameCount { return index != start ? index : nil }
            guard await stillWanted() else { return nil }
            let skipped = await skips(next)
            guard await stillWanted() else { return nil }
            index = next
            if !skipped { return index }
        }
    }

    /// Fast advancement to the next frame with what `fastAdvancementType` looks for.  One scan at a time: a press replaces the
    /// running scan, and a scan whose user has moved on (or whose sequence was closed) moves nothing.
    func transition(until fastAdvancementType: FastAdvancementType, forwards: Bool) {
        fastAdvanceTask?.cancel()
        let start = self.currentIndex
        fastAdvanceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let target = await Self.fastAdvanceStop(
                from: start, forwards: forwards, frameCount: self.frames.count,
                skips: { @MainActor @Sendable [weak self] index in
                    guard let self, index >= 0, index < self.frames.count else { return false }
                    let view = self.frames[index]
                    @MainActor func known() -> Bool? {
                        let observer = view.frameObserver
                        return Self.skipsFrame(fastAdvancementType,
                                               positive: observer.numberOfPositiveOutliers,
                                               negative: observer.numberOfNegativeOutliers,
                                               undecided: observer.numberOfUndecidedOutliers,
                                               viewCount: view.outlierViews?.count)
                    }
                    // unknown counts are loaded and then judged (owner decision D14); still unknown: stop there
                    if let skip = known() { return skip }
                    await self.loadOutlierCounts(of: view)
                    return known() ?? false
                },
                stillWanted: { @MainActor @Sendable [weak self] in
                    guard let self else { return false }
                    return !Task.isCancelled && self.currentIndex == start
                })
            guard let target, !Task.isCancelled, self.currentIndex == start else { return }
            self.currentIndex = target
        }
    }

    /// The user changed `frame`'s decisions: write them down now, so that nothing that happens before the save timer fires
    /// can lose them, and queue the frame for its save, which every further edit puts off again.  A burst of clicks is
    /// one save, and the frame counts as pending work (a Close or a Quit asks first) until it is written.
    func frameEdited(_ frame: FrameAirplaneRemover) async {
        await frame.writeOutliersRemoveReasons()
        await self.frameSaveQueue.readyToSave(frame: frame) { [weak self] in
            await self?.refresh(frame: frame)
        }
    }

    /// The outlier window's rows when no Information-tool box picked them (E6 of the parity plan): every group the current frame draws,
    /// largest first, and again when the frame changes, as the desktop client's window does.  The window opened from the menu listed
    /// nothing until the tool had filled it.  Rows an Information drag made for this frame are left alone.
    func fillOutlierGroupTableForCurrentFrame() async {
        let frameView = currentFrameView
        guard let frame = frameView.frame, let views = frameView.outlierViews else { return }
        if outlierGroupWindowFrame?.frameIndex == frame.frameIndex, !outlierGroupTableRows.isEmpty { return }
        await frame.loadOutliersWithNeighbours() // the features read them
        var rows: [OutlierGroupTableRow] = []
        for view in views where view.group.size > 40 { // the size the frame draws, and the desktop window's OutlierOverlay.isLarge
            rows.append(await OutlierGroupTableRow(view.group))
        }
        rows.sort { $0.size > $1.size }
        // the frame may have changed, or an Information drag filled the table, while this one was loading
        guard !Task.isCancelled else { return }
        if outlierGroupWindowFrame?.frameIndex == frame.frameIndex, !outlierGroupTableRows.isEmpty { return }
        outlierGroupWindowFrame = frame
        outlierGroupTableRows = rows
    }

    /// Run the decision tree over every frame that has outliers, with the settings the one-frame command uses (the desktop client's
    /// "Decision Tree, All Frames", which the gui now has too).  Each frame it changes is marked as changed, which queues its save and
    /// with it the new final image, as the daemon does for the same command.
    /// A frame the tree changed nothing on is not marked, so it is not saved again and can be released behind the sweep.
    /// `disable()` cancels it, and it then ends after the frame it is on.  `visited` is told of each frame judged.
    @discardableResult
    func applyDecisionTreeToAllFrames(
      visited: @escaping @Sendable (_ frameIndex: Int) async -> Void = { _ in }) -> Task<Void, Never>
    {
        guard !isDisabled, isAvailable(.decisionTree) else { return Task {} }
        let overwrite = !classifyOnlyUnclassified
        let minimumSize = minimumClassificationSize
        let previous = decisionTreeTask
        previous?.cancel()
        decisionTreeRun += 1
        let run = decisionTreeRun
        isApplyingDecisionTree = true
        let task = Task.detached(priority: .userInitiated) { [self] in
            await previous?.value
            let all = await MainActor.run { self.frames.compactMap { $0.frame } }
            await applyDecisionTreeSweep(
              over: all, overwrite: overwrite, minimumSize: minimumSize,
              mayRelease: { frame, _ in
                  // keep the frames around the current one, and the selected ones
                  let (center, selected) = await MainActor.run { (self.currentIndex, self.selectedFrameIndices) }
                  return abs(frame.frameIndex - center) > OutlierMemoryWindow.keepRadius
                    && !selected.contains(frame.frameIndex)
              },
              visited: { frame, _ in await visited(frame.frameIndex) }) // a changed frame is marked, which queues its save
            // nothing of a closed sequence is loaded again
            if !Task.isCancelled {
                await MainActor.run { self.updateOutlierWindow() }
                let current = await MainActor.run { self.currentFrameView }
                await current.setOutlierGroups(forced: true)
            }
            await MainActor.run {
                if self.decisionTreeRun == run { self.isApplyingDecisionTree = false }
            }
        }
        decisionTreeTask = task
        return task
    }

    /// Write out every edit still waiting for its save (the sequence is being closed), and return once they are on disk.
    func flushSaves() async {
        // a frame being classified may still be marked as changed
        await decisionTreeTask?.value
        let edited = self.frames.compactMap { $0.frame }
        await frameSaveQueue.flush(frames: edited, includeUnqueuedEdits: true)
    }

    // used when advancing between frames
    func saveToFile(frame frameToSave: FrameAirplaneRemover,
                    completionClosure: @Sendable @escaping () async -> Void)
    {
        Log.d("saveToFile frame \(frameToSave.frameIndex)")
        let frameSaveQueue = self.frameSaveQueue 
        Task.detached(priority: .userInitiated) {
            await frameSaveQueue.readyToSave(frame: frameToSave,
                                             completionClosure: completionClosure)
        }
    }

    // starts or stops video from playing
    func togglePlay() {
        if !self.videoPlaying {
            self.videoPlaying = true
            // an update already running would go on loading under the playback
            outlierWindowTask?.cancel()

            self.previousInteractionMode = self.interactionMode
            // cannot edit while playing video
            self.interactionMode = .scrub

            Log.d("playing @ \(self.videoPlaybackFramerate) fps")

            let interval = 1/Double(self.videoPlaybackFramerate)

            self.backgroundColor = .black

            // seed the prefetch cache with the first lookahead frames before the loop starts
            switch self.videoPlayMode {
            case .forward:
                let seedEnd = min(currentIndex + videoPrefetchLookahead + 1, frames.count)
                for i in currentIndex..<seedEnd { prefetchVideoFrame(i) }
            case .reverse:
                let seedStart = max(currentIndex - videoPrefetchLookahead, 0)
                for i in stride(from: currentIndex, through: seedStart, by: -1) { prefetchVideoFrame(i) }
            }

            videoPlaybackTask = Task {
                while(!Task.isCancelled) {

                    let startTime = NSDate().timeIntervalSince1970

                    var nextVideoFrame: Int = 0

                    switch self.videoPlayMode {
                    case .forward:
                        nextVideoFrame = self.currentIndex + 1

                    case .reverse:
                        nextVideoFrame = self.currentIndex - 1
                    }

                    if nextVideoFrame >= self.frames.count {
                        self.stopVideo()
                        self.currentIndex = self.frames.count - 1
                    } else if nextVideoFrame < 0 {
                        self.stopVideo()
                        self.currentIndex = 0
                    } else {
                        self.currentIndex = nextVideoFrame
                        switch self.videoPlayMode {
                        case .forward:
                            self.prefetchVideoFrame(self.currentIndex + self.videoPrefetchLookahead)
                        case .reverse:
                            self.prefetchVideoFrame(self.currentIndex - self.videoPrefetchLookahead)
                        }
                        self.evictVideoPrefetchCache(currentIndex: self.currentIndex)
                    }

                    let secondsLeft = interval - (NSDate().timeIntervalSince1970 - startTime)
                    if(secondsLeft > 0) {
                        try? await Task.sleep(nanoseconds: UInt64(secondsLeft*1_000_000_000))
                    }
                }
            }
        } else {
            stopVideo()
        }
    }

    func stopVideo() {
        let wasPlaying = self.videoPlaying
        videoPlaybackTask?.cancel()
        videoPrefetchCache.removeAll()

        if let previous = self.previousInteractionMode {
            self.interactionMode = previous
            self.previousInteractionMode = nil
        }

        self.videoPlaying = false
        self.backgroundColor = ViewModel.defaultBackgroundColor
        // not when nothing was playing: closing a sequence stops the video too, and must start no loads
        if wasPlaying { updateOutlierWindow() }
    }

    private func prefetchVideoFrame(_ index: Int) {
        guard index >= 0 && index < frames.count else { return }
        guard videoPrefetchCache[index] == nil else { return }
        let frameVM = frames[index]
        let mode = self.frameViewMode
        guard let frame = frameVM.frame,
              let url = frame.imageAccessor.urlForImage(
                frameIndex: frame.frameIndex,
                ofType: mode,
                atSize: .preview
              )
        else { return }
        Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: url) else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                guard let image = NSImage(data: data) else { return }
                self.videoPrefetchCache[index] = image
            }
        }
    }

    private func evictVideoPrefetchCache(currentIndex: Int) {
        switch videoPlayMode {
        case .forward:
            for key in videoPrefetchCache.keys where key < currentIndex - 2 {
                videoPrefetchCache.removeValue(forKey: key)
            }
        case .reverse:
            for key in videoPrefetchCache.keys where key > currentIndex + 2 {
                videoPrefetchCache.removeValue(forKey: key)
            }
        }
    }

    func goToFirstFrameButtonAction() {
        self.currentIndex = 0
    }

    func goToLastFrameButtonAction() {
        self.currentIndex = self.frames.count-1
    }

    func fastPreviousButtonAction() {
        if self.fastAdvancementType == .normal {
            self.transition(numberOfFrames: -self.fastSkipAmount)
        } else {
            self.transition(until: self.fastAdvancementType,
                            forwards: false)
        }
    }

    func fastForwardButtonAction() {
        if self.fastAdvancementType == .normal {
            self.transition(numberOfFrames: self.fastSkipAmount)
        } else {
            self.transition(until: self.fastAdvancementType,
                            forwards: true)
        }
    }

    var currentFrameUsesOutliers: Bool {
        switch currentFrameHighLevelCleanMethod {
        case .automatic:
            switch currentFrameAutoPreservationMode {
            case .yes:
                true
            case .no:
                false
            }
        case .selective:
            true
        case .dirty:
            false
        }
    }

    var currentFrameHighLevelCleanMethod: HighLevelCleanMethod = .automatic {
        didSet {
            self.updateCleanMethod()
        }
    }
    
    var currentFrameAutoPreservationMode: AutoPreservationMode = .no  {
        didSet {
            self.updateCleanMethod()
        }
    }

    /// Gives the current frame a new clean method in one step, setting the two published
    /// choices without their didSets so no intermediate mode is ever applied to the frame.
    func applyCleanMethodToCurrentFrame(_ method: CleanMethod) {
        switch method {
        case .automatic(let useOutliers):
            self._currentFrameHighLevelCleanMethod = .automatic
            self._currentFrameAutoPreservationMode = useOutliers ? .yes : .no
        case .selective, .dirty:
            self._currentFrameHighLevelCleanMethod = HighLevelCleanMethod(method)
            self._currentFrameAutoPreservationMode = .no
        }
        if getCleanMethod(forFrame: currentIndex) != method {
            self.set(cleanMethod: method, forFrame: currentIndex)
        }
    }

    // update the CleanMethod for the current frame
    // from the two vars above
    private func updateCleanMethod() {
        let newMethod = CleanMethod(
            highLevelCleanMethod: currentFrameHighLevelCleanMethod,
            autoPreservationMode: currentFrameAutoPreservationMode
        )
        let oldMethod = getCleanMethod(forFrame: currentIndex)
        if oldMethod != newMethod {
            self.set(
              cleanMethod: newMethod,
              forFrame: currentIndex
            )
            // XXX show outliers if necessary
        }
    }
    
    
    /// The render in flight, so that Cancel and closing the sequence can stop ffmpeg.
    var videoRenderTask: Task<Void, Never>?

    /// Which render `videoRenderTask` is, so that one that was replaced does not put the flag down under its successor.
    var videoRenderToken = UUID()

/*
    func processHorizonForAllFrames(redo: Bool = false) async throws {

        if let frame = await self.frames[0].frame {
            try await frame.processHorizonForAllFrames(redo: redo)
        }

        Log.d("done with all horizons")
        
    }*/
}

/// Something that holds off idle system sleep between `begin` and `end`.
protocol SleepBlocking: AnyObject {
    func begin(light: Bool)
    func end()
}

/// Holds a `SleepBlocking` for as long as any kind of work is going, and not otherwise: it begins on the first kind to
/// become active and ends when the last one stops, so a sequence that is merely open never holds it.  The Light profile's
/// weaker activity is chosen by `light`, read when the hold begins.
@MainActor
final class WorkSleepHold {
    enum Kind: Hashable { case run, render, extraction }

    private let blocker: SleepBlocking
    var light: () -> Bool
    private var active = Set<Kind>()
    private(set) var isHolding = false

    init(blocker: SleepBlocking, light: @escaping () -> Bool = { false }) {
        self.blocker = blocker
        self.light = light
    }

    func set(_ kind: Kind, active isActive: Bool) {
        if isActive { active.insert(kind) } else { active.remove(kind) }
        if !active.isEmpty && !isHolding {
            isHolding = true
            blocker.begin(light: light())
        } else if active.isEmpty && isHolding {
            isHolding = false
            blocker.end()
        }
    }

    /// Lets go whatever is still going, for when the sequence is closed.
    func release() {
        active.removeAll()
        if isHolding {
            isHolding = false
            blocker.end()
        }
    }
}

final class AppNapDisabler: SleepBlocking {
    private var activity: NSObjectProtocol?

    /// `.userInitiated` keeps the machine's full attention on a run in Full and Balanced.
    /// Under Light it drops to a background activity — still holding off idle system sleep,
    /// which a long run needs, but no longer asking the system to favour star over other apps.
    func begin(light: Bool = false) {
        end()
        let options: ProcessInfo.ActivityOptions = light
            ? [.background, .idleSystemSleepDisabled, .suddenTerminationDisabled]
            : [.userInitiated, .idleSystemSleepDisabled, .suddenTerminationDisabled]
        activity = ProcessInfo.processInfo.beginActivity(
            options: options,
            reason: "Long-running video processing"
        )
    }

    func end() {
        if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }
}

// Shared state protected by actor
actor FrameAccumulator {
    var frames: [FrameAirplaneRemover] = []
    var numberLoaded = 0

    func append(_ frame: FrameAirplaneRemover) -> Int {
        let insertAt = frames.firstIndex { $0.frameIndex > frame.frameIndex } ?? frames.count
        frames.insert(frame, at: insertAt)
        numberLoaded += 1
        return numberLoaded
    }

    func allFrames() -> [FrameAirplaneRemover] {
        frames
    }
}

actor IndexDistributor {
    private var next = 0
    private let max: Int

    init(max: Int) { self.max = max }

    func nextIndex() -> Int? {
        guard next < max else { return nil }
        defer { next += 1 }
        return next
    }
}

/// Runs an outlier edit of a frame. A failure is logged and reported, so that an edit which could not be written does not
/// look done (it would be back, or missing, when the sequence is reopened).
func runOutlierEdit(frameIndex: Int,
                    reportingTo sequence: ImageSequenceViewModel?,
                    _ edit: @Sendable () async throws -> Void) async
{
    do {
        try await edit()
    } catch {
        Log.e("error editing outliers of frame \(frameIndex): \(error)")
        await sequence?.report(error: localized("ui.error_processing_frame", frameIndex, error))
    }
}
