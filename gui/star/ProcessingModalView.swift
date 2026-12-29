import SwiftUI
import AppKit
import ImageIO
import StarCore
import logging

/// The modal star puts up while it is processing frames: what each step is doing, and how
/// well the frames are lining up, without the user having to know that the left panel
/// exists or what its columns of numbers mean.
///
/// Dismissing it leaves the run going and hands the window back, so the user can look
/// through frames that are already done; the left panel and everything else are exactly as
/// they were.  Stopping it stops the run, the same way the Stop button under the frame
/// does.
///
/// Presented as an `.overlay` rather than as a member of a `ZStack` or as a `.sheet`: an
/// overlay is sized by what it is attached to and reports nothing back, so this panel can
/// never become part of the window's minimum size — the mistake that once let a hand-drawn
/// alert grow the main window to 1452x3104 (see the note in `ContentView`).
///
/// This is only the wiring: everything drawn lives in `ProcessingModalPanel`, which takes
/// values rather than reading the view model, and so can be rendered — and looked at — on
/// its own.
struct ProcessingModalView: View {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel
    @Environment(\.openWindow) private var openWindow

    private var steps: [ProcessingStepProgress] { viewModel.processingSteps }

    private var hasStarAlignmentData: Bool {
        viewModel.starAlignmentInfo.contains { !$0.isEmpty }
    }

    private var hasEarthAlignmentData: Bool {
        viewModel.earthAlignmentInfo.contains { !$0.isEmpty }
    }

    /// Whether the charts are drawn, kept in preferences rather than in this view's state:
    /// the view is rebuilt every time the modal is dismissed and brought back.
    private var showAlignment: Binding<Bool> {
        Binding(
          get: { viewModel.userPreferences.showsAlignmentInProcessingWindow },
          set: { viewModel.userPreferences.showAlignmentInProcessingWindow = $0 }
        )
    }

    /// The concurrency field's own focus scope.  Separate from the right panel's, which is
    /// a different `@FocusState` property in a different view, so both may claim
    /// `.numberOfFramesToProcessConcurrently` without fighting over the keyboard.
    @FocusState private var focusedField: FocusedField?

    /// How fast each step is going, for the estimate in the header: the view model's, which
    /// the menu-bar wand reads too.  `body` also feeds it as it draws, which is harmless
    /// next to the view model's own feed, and not state the view draws, so updating it does
    /// not ask for another pass.
    private var rates: StepRateTracker { viewModel.stepRates }

    /// What star is doing now, across every running step.
    private func headline(for steps: [ProcessingStepProgress]) -> String? {
        return ProcessingHeadline.text(
          steps: steps,
          extraction: viewModel.extractionProgress,
          hasPlan: viewModel.processingHasPlan,
          framesComplete: viewModel.count(for: .complete),
          frameCount: viewModel.frames.count,
          paused: viewModel.isPaused
        )
    }

    /// The newest finished frame's processed picture, at the preview size (processing writes
    /// previews; a thumbnail of a processed frame may not exist).  nil while none is complete.
    private var newestFrameURL: URL? {
        guard let index = viewModel.newestCompleteFrameIndex,
              index < viewModel.frames.count,
              let frame = viewModel.frames[index].frame
        else { return nil }
        return frame.imageAccessor.nameForImage(frameIndex: index, ofType: .final, atSize: .preview)
          .map { URL(fileURLWithPath: $0) }
    }

    /// The processed pictures of the longest run of finished frames, in frame order.
    private var flipbookURLs: [URL] {
        viewModel.longestCompleteRun.compactMap { index in
            guard index < viewModel.frames.count,
                  let frame = viewModel.frames[index].frame,
                  let path = frame.imageAccessor.nameForImage(frameIndex: index, ofType: .final, atSize: .preview)
            else { return nil }
            // saying it is not a directory spares a look at the disk for each of them
            return URL(fileURLWithPath: path, isDirectory: false)
        }
    }

    private var showsFlipbook: Binding<Bool> {
        Binding(
          get: { viewModel.processingThumbnailShowsFlipbook },
          set: { viewModel.processingThumbnailShowsFlipbook = $0 }
        )
    }

    var body: some View {
        let steps = self.steps
        // Feed the rates before anything asks them for an estimate.
        let _ = rates.observe(steps)
        let estimates = Dictionary(uniqueKeysWithValues: steps.compactMap { step in
            rates.secondsRemaining(for: step).map { (step.type, $0) }
        })
        ProcessingModalPanel(
          framesComplete: viewModel.count(for: .complete),
          frameCount: viewModel.frames.count,
          newestFrameURL: newestFrameURL,
          flipbookURLs: flipbookURLs,
          showsFlipbook: showsFlipbook,
          steps: steps,
          extraction: viewModel.extractionProgress,
          statusText: viewModel.processingStatusText ?? viewModel.waitingForFramesText,
          headline: headline(for: steps),
          overall: ProcessingHeadline.overallText(steps: steps, secondsRemaining: { rates.secondsRemaining(for: $0) }),
          stepEstimates: estimates,
          showAlignment: showAlignment,
          cameraMoving: viewModel.cameraMotion == .moving,
          cleanMethod: viewModel.cleanMethod,
          openAlignmentWindow: { openWindow(id: StarApp.alignmentWindowName) },
          stop: { viewModel.stopProcessing() },
          isPaused: viewModel.isPaused,
          togglePause: {
              if viewModel.isPaused {
                  viewModel.resumeProcessing()
              } else {
                  viewModel.pauseProcessing()
              }
          },
          dismiss: { viewModel.processingModalShowing = false },
          openSettings: { viewModel.openSettingsFromProcessingModal() },
          concurrencyContent: {
              // The same control the right panel carries, which this modal covers up while
              // it is on screen.  Editing it while a run is going is the point: a changed
              // config goes through `ConfigManager.onUpdate` to
              // `FrameGraphBuilder.update(from:)`, which moves every gate, the memory budget
              // and the operation queue's width there and then.
              ResourceProfileView(textColor: .gray, fixedStatusWidth: true)
                .font(.caption)
          }
        ) {
            alignmentCharts
        }
    }

    /// The same deviation chart the left panel and the alignment window draw, at a size
    /// worth looking at.  Earth only when this sequence aligns the earth at all.
    @ViewBuilder
    private var alignmentCharts: some View {
        if hasStarAlignmentData {
            Text(localized("ui.deviation_in_star_alignment"))
              .font(.caption)
              .foregroundColor(.gray)
            AlignmentDeviationChart(
              frames: viewModel.starAlignmentInfo,
              foregroundColor: .white,
              imageWidth: viewModel.config.config().imageWidth,
              imageHeight: viewModel.config.config().imageHeight
            )
              .frame(height: 220)

            if viewModel.allowEarthAlignment,
               hasEarthAlignmentData
            {
                Text(localized("ui.deviation_in_earth_alignment"))
                  .font(.caption)
                  .foregroundColor(.gray)
                AlignmentDeviationChart(
                  frames: viewModel.earthAlignmentInfo,
                  foregroundColor: .white,
                  imageWidth: viewModel.config.config().imageWidth,
                  imageHeight: viewModel.config.config().imageHeight
                )
                  .frame(height: 220)
            }
        } else {
            // Nothing has aligned yet.  An empty chart here reads as a failure rather than
            // as a step that has not run, so say which it is — in the space the chart will
            // take, so the panel does not jump when the first result lands.
            Text(localized("ui.waiting_for_alignment_data"))
              .foregroundColor(.gray)
              .frame(maxWidth: .infinity)
              .frame(height: 220)
        }
    }
}

/// Everything the processing modal draws, over values rather than over a view model.
///
/// Split out so the layout can be rendered without a loaded image sequence behind it —
/// these are the numbers and the translated labels that decide whether a row fits.
struct ProcessingModalPanel<AlignmentContent: View, ConcurrencyContent: View>: View {
    let framesComplete: Int
    let frameCount: Int

    /// The newest finished frame's picture, shown at the heading's trailing end; nil leaves its box
    /// empty (or showing the previous picture), so nothing beside it moves.
    var newestFrameURL: URL? = nil

    /// The pictures the thumbnail loops while `showsFlipbook` is on.
    var flipbookURLs: [URL] = []

    /// Whether the thumbnail is the flipbook or the newest frame; a click on it toggles.
    var showsFlipbook: Binding<Bool> = .constant(true)
    let steps: [ProcessingStepProgress]

    /// How far extracting the video's frames has got; nil when the frames did not come from a video being extracted,
    /// which is when the extraction row is not shown.
    var extraction: FrameExtractionProgress? = nil

    /// What the run is doing, for a run that cannot yet be counted in operations — shown
    /// under the title in place of the frames-complete line.  Normally `nil`: a run that
    /// builds a frame graph has operations to count from the start, and the frames-complete
    /// line is the more useful of the two.
    var statusText: String? = nil

    /// One sentence on what is happening right now and why, with a time estimate when one
    /// can be given; drawn directly under the frames-complete line.
    var headline: String? = nil

    /// How long the whole run has left, shown first under the title.
    var overall: String? = nil

    /// Seconds left for each step that has a measured rate, shown beside its bar.
    var stepEstimates: [OperationType: TimeInterval] = [:]

    /// Whether the alignment charts are drawn.  Off is what the toggle in the alignment
    /// heading gives, and it takes the tallest part of the panel with it.
    @Binding var showAlignment: Bool

    /// Whether the camera moved during the sequence; picks the wording of the alignment explanation.
    var cameraMoving: Bool = false

    /// The run's processing mode; named in the opening line of the steps explanation.
    var cleanMethod: CleanMethod = .selective

    /// Opens the alignment window; nil leaves the button out.
    var openAlignmentWindow: (() -> Void)? = nil

    /// Whether the explanation of the alignment charts is up over the panel.
    @State private var showingAlignmentInfo = false

    /// Whether the explanation of the steps is up over the panel.
    @State private var showingStepsInfo = false

    let stop: () -> Void

    /// Whether the run is paused, which turns Pause Processing into Resume Processing.
    var isPaused: Bool = false
    var togglePause: () -> Void = {}

    let dismiss: () -> Void

    /// The gear right of Preview: the processing settings, over the panel.
    let openSettings: () -> Void

    /// How many frames the run may work on at once.  A slot rather than a value for the
    /// same reason `alignmentContent` is one: the editor for it reaches into the
    /// environment for a `ViewModel` (its cursor modifier does), and a panel that needs one
    /// of those is a panel nothing can render on its own.
    @ViewBuilder let concurrencyContent: () -> ConcurrencyContent

    @ViewBuilder let alignmentContent: () -> AlignmentContent

    /// The least the panel is ever wide; a language whose headings or step names need more
    /// makes it wider (see `width(steps:extraction:)`).
    static var minimumWidth: CGFloat { 640 }

    /// What the panel's own padding takes off its width: 20 each side of the steps' list.
    static var contentPadding: CGFloat { 40 }

    /// The panel's width for these rows: 640, or what the columns of the steps' list need in
    /// this language with its padding, whichever is more.  English stays 640.
    static func width(steps: [ProcessingStepProgress], extraction: Bool) -> CGFloat {
        width(for: ProcessingColumns.measured(steps: steps, extraction: extraction))
    }

    static func width(for columns: ProcessingColumns) -> CGFloat {
        max(minimumWidth, columns.required + contentPadding)
    }

    private var panelWidth: CGFloat {
        Self.width(steps: steps, extraction: extraction != nil)
    }

    var body: some View {
        ZStack {
            // Dims the window and swallows every click, which is what makes this modal
            // rather than one more panel the user can reach around.
            Rectangle()
              .fill(Color.black.opacity(0.6))
              .contentShape(Rectangle())
              .onTapGesture { }

            VStack(alignment: .leading, spacing: 0) {
                header
                Divider()
                // A `ScrollView` takes every point it is offered, which would leave the
                // panel the full height of the window with the content huddled at the top.
                // Offering the plain content first lets the panel hug it, and only the
                // sequences big enough to overflow — two alignment charts on a short
                // window — fall through to something that scrolls.
                ViewThatFits(in: .vertical) {
                    content
                    ScrollView { content }
                }
                Divider()
                footer
            }
              // Width is fixed; height is whatever the content comes to.  No `maxHeight`,
              // which would stretch the panel to the height it was offered and leave the
              // content floating in the middle of it — the cap on a tall run is the
              // `ScrollView` that `ViewThatFits` falls through to.
              .frame(width: panelWidth)
              .background(Color(white: 0.18))
              .cornerRadius(14)
              .shadow(radius: 24)
              .padding(20)

            if showingAlignmentInfo {
                AlignmentInfoOverlay(cameraMoving: cameraMoving) { showingAlignmentInfo = false }
            }
            if showingStepsInfo {
                // What the Steps list below shows, in the order it stacks them: the canonical
                // step order, which does not shuffle as steps move from Done to Processing.
                StepsInfoOverlay(
                  info: ProcessingStepsInfo.make(cameraMoving: cameraMoving,
                                                 cleanMethod: cleanMethod,
                                                 steps: steps.map(\.type),
                                                 showsExtraction: extraction != nil)
                ) { showingStepsInfo = false }
            }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            ProcessingStepsView(steps: steps, extraction: extraction, estimates: stepEstimates,
                                showInfo: { showingStepsInfo = true })
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(localized("ui.alignment_2"))
                      .font(.headline)
                      .foregroundColor(.white)
                    AlignmentInfoButton { showingAlignmentInfo = true }
                    if let openAlignmentWindow {
                        Button(action: openAlignmentWindow) {
                            Image(systemName: "arrow.up.forward.app")
                        }
                          .buttonStyle(.borderless)
                          .foregroundColor(.gray)
                          .help(localized("ui.open_alignment_window_help"))
                    }
                    Spacer()
                    Toggle(localized("ui.show_alignment_results"), isOn: $showAlignment)
                      .toggleStyle(.checkbox)
                      .font(.caption)
                      .foregroundColor(.gray)
                      .help(localized("ui.show_alignment_results_help"))
                }
                if showAlignment {
                    alignmentContent()
                }
            }
        }
          .padding(20)
          .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        // Top-aligned, so the thumbnail does not move when the text on either side of it
        // grows or shrinks a line.
        HStack(alignment: .top, spacing: 12) {
            ProcessingRobotView()

            VStack(alignment: .leading, spacing: 2) {
                Text(localized("ui.processing_frames"))
                  .font(.title2)
                  .foregroundColor(.white)
                  .accessibilityIdentifier("processing.modal")
                // The status line wins while there is one: it says what star is doing,
                // where the count would be describing a sequence this run is in the middle
                // of taking apart — "40 / 40 frames complete" over a run that has just
                // started reads as finished.
                Text(statusText ?? localized("progress.frames_complete",
                                             framesComplete, frameCount))
                  .font(.caption)
                  .foregroundColor(.gray)
                if let overall {
                    Text(overall)
                      .font(.caption.weight(.semibold))
                      .foregroundColor(.white)
                      .fixedSize(horizontal: false, vertical: true)
                      .accessibilityIdentifier("processing.overall")
                }
                if let headline {
                    Text(headline)
                      .font(.caption)
                      .foregroundColor(.white.opacity(0.85))
                      .fixedSize(horizontal: false, vertical: true)
                      .accessibilityIdentifier("processing.headline")
                }
            }
            Spacer()
            ProcessingFrameThumbnail(url: newestFrameURL, flipbookURLs: flipbookURLs,
                                     showsFlipbook: showsFlipbook)
              .background(GeometryReader { geometry in
                  Color.clear.preference(key: ProcessingThumbnailFrameKey.self,
                                         value: geometry.frame(in: .global))
              })
            concurrencyContent()
        }
          .padding(20)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            // Stacked, so that the two long labels leave the Preview side its room.
            VStack(alignment: .leading, spacing: 8) {
                Button(action: stop) {
                    Text(localized("ui.stop_processing"))
                      .foregroundColor(.white)
                      .padding(.horizontal, 10)
                      .padding(.vertical, 5)
                      .background(Color.red.opacity(0.8))
                      .cornerRadius(6)
                }
                  .buttonStyle(PlainButtonStyle())
                  .help(localized("ui.cancel_all_pending_processing_operations"))
                  .accessibilityIdentifier("processing.stop")

                Button(action: togglePause) {
                    Text(localized(ProcessingPauseRole.current(isPaused: isPaused).labelKey))
                      .foregroundColor(.white)
                      .padding(.horizontal, 10)
                      .padding(.vertical, 5)
                      .background(isPaused ? Color.blue : Color(white: 0.4))
                      .cornerRadius(6)
                }
                  .buttonStyle(PlainButtonStyle())
                  .help(localized(ProcessingPauseRole.current(isPaused: isPaused).helpKey))
                  .accessibilityIdentifier("processing.pause")
            }

            Spacer()

            HStack(spacing: 12) {
                Text(localized("ui.preview_while_processing_help"))
                  .font(.caption)
                  .foregroundColor(.white)
                  .multilineTextAlignment(.trailing)
                  .fixedSize(horizontal: false, vertical: true)
                  .frame(maxWidth: 320, alignment: .trailing)
                Button(localized("ui.preview"), action: dismiss)
                  .keyboardShortcut(.defaultAction)
                  .help(localized("ui.preview_while_processing_help"))
                Button(action: openSettings) {
                    Text("⚙")
                      .font(.system(size: 28))
                      .foregroundColor(.white)
                }
                  .buttonStyle(PlainButtonStyle())
                  .help(localized("ui.processing_settings"))
                  .accessibilityIdentifier("processing.settings")
            }
        }
          .padding(20)
    }
}

/// What the processing dialog's second button does.
enum ProcessingPauseRole: Equatable {
    case pause
    case resume

    static func current(isPaused: Bool) -> ProcessingPauseRole { isPaused ? .resume : .pause }

    var labelKey: String { self == .pause ? "ui.pause_processing" : "ui.resume_processing" }
    var helpKey: String { self == .pause ? "ui.pause_processing_help" : "ui.resume_processing_help" }
}

/// The widths of the step rows' columns, which every row shares so the numbers line up under
/// their headings.  Each is the constant it always was, or more when a word of its text (a
/// heading, a step name) is wider: a cell narrower than a word breaks the word in two or
/// truncates it with an ellipsis.  The desktop's `ProcessingColumns` is the same.
struct ProcessingColumns: Equatable {
    static let nameWidth: CGFloat = 180
    static let numberWidth: CGFloat = 46
    /// The time-left column between each bar and its counts.
    static let etaWidth: CGFloat = 56
    static let rowGap: CGFloat = 12
    /// The bar is the cell that gives way, but not below this.
    static let minimumBarWidth: CGFloat = 80

    let name: CGFloat
    let number: CGFloat
    let eta: CGFloat

    /// The three number columns together: also the width of the "n of m complete" count.
    var count: CGFloat { number * 3 }

    /// Every column and the gaps between them (name, bar, time left, counts), with the bar at its least.
    var required: CGFloat { name + eta + count + Self.rowGap * 3 + Self.minimumBarWidth }

    static func measured(steps: [ProcessingStepProgress], extraction: Bool) -> ProcessingColumns {
        measured(stepNames: steps.map { $0.type.stepName }, extraction: extraction)
    }

    static func measured(stepNames: [String], extraction: Bool) -> ProcessingColumns {
        let caption = NSFont.monospacedDigitSystemFont(
          ofSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
        let callout = NSFont.preferredFont(forTextStyle: .callout)
        let headings = TextFit.widestWord(
          [localized("ui.queued"), localized("ui.running"), localized("ui.done")], font: caption)
        // The count under the extraction row is three number columns wide, so the widest
        // word of "n of m complete" sets a third of it.
        let ofM = TextFit.widestWord([localized("ui.n_of_m_complete", 99999, 99999)], font: caption)
        // The heading may wrap at its space; an estimate is one line, as long as the longest
        // the column shows ("9 h 59 min").
        let eta = max(
          TextFit.widestWord([localized("ui.time_left")], font: caption),
          TextFit.widestWord([ProcessingHeadline.duration(9 * 3600 + 59 * 60)], font: caption, wholeText: true))
        let names = TextFit.widestWord(
          stepNames + (extraction ? [localized("ui.processing_step_extracting_video")] : []), font: callout)
        return ProcessingColumns(
          name: max(nameWidth, names),
          number: max(numberWidth, headings, ofM / 3),
          eta: max(etaWidth, eta))
    }
}

/// Measuring translated text, to size a column from what it will hold.
enum TextFit {
    /// Room beyond the measured width, for the rounding between measuring and drawing.
    static let slack: CGFloat = 1

    /// The width of the widest word of `texts` (split at spaces and line breaks) in `font`, or
    /// of the widest whole text with `wholeText`.
    static func widestWord(_ texts: [String], font: NSFont, wholeText: Bool = false) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        func width(_ text: String) -> CGFloat {
            (text as NSString).size(withAttributes: attributes).width
        }
        let pieces = wholeText ? texts : texts.flatMap { $0.split(whereSeparator: { $0 == " " || $0.isNewline }).map(String.init) }
        return (pieces.map(width).max() ?? 0).rounded(.up) + slack
    }
}

/// One bar per processing step, stacked in the order `ProcessingSteps.types` gives them.
struct ProcessingStepsView: View {
    let steps: [ProcessingStepProgress]
    /// The video extraction, shown as the first row, above the horizon; nil for frames that are not being extracted from a video.
    var extraction: FrameExtractionProgress? = nil
    /// Seconds left per step, for the column beside the bars.
    var estimates: [OperationType: TimeInterval] = [:]
    /// Opens the explanation of the steps; nil leaves the info button out.
    var showInfo: (() -> Void)? = nil

    private let doneColor: Color = .green
    private let runningColor: Color = .yellow
    private let queuedColor = Color(white: 0.32)
    /// For what is finished, or has nothing left: quieter than the white of what is live.
    private let settledColor = Color(white: 0.68)

    /// Wide enough for the widest word of every translated heading and step name at its
    /// font, shared by every row: the constants of `ProcessingColumns`, or more.
    private var columns: ProcessingColumns {
        ProcessingColumns.measured(steps: steps, extraction: extraction != nil)
    }

    private func etaText(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds.isFinite else { return "" }
        return ProcessingHeadline.duration(seconds)
    }

    private func etaColumn(_ text: String, color: Color = .white, columns: ProcessingColumns) -> some View {
        // A heading wraps at its space; an estimate is one line and the column is as wide as
        // the longest one.
        Text(text)
          .font(.caption)
          .monospacedDigit()
          .foregroundColor(color)
          .lineLimit(2)
          .multilineTextAlignment(.trailing)
          .fixedSize(horizontal: false, vertical: true)
          .frame(width: columns.eta, alignment: .trailing)
    }

    /// Steps with something to count and nothing left queued or running.  A step with no
    /// operations yet is still being planned, which is not done.
    private var doneSteps: [ProcessingStepProgress] {
        steps.filter { $0.hasWork && $0.queued == 0 && $0.running == 0 }
    }

    private var processingSteps: [ProcessingStepProgress] {
        steps.filter { !($0.hasWork && $0.queued == 0 && $0.running == 0) }
    }

    var body: some View {
        let columns = self.columns
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(localized("ui.steps"))
                  .font(.headline)
                  .foregroundColor(.white)
                if let showInfo {
                    StepsInfoButton(action: showInfo)
                }
            }

            if let extraction {
                extractionRow(extraction, columns: columns)
            }

            if steps.isEmpty && extraction == nil {
                // Every step this configuration takes turned out to have nothing left to
                // do — a re-run over a sequence that is already finished.  Rare, and over
                // quickly, but a lone heading with nothing under it looks broken.
                Text(localized("ui.nothing_to_do"))
                  .foregroundColor(.gray)
            }

            // Done above, Processing beneath it.  Each heading is there only while it has
            // rows, so a finishing step moves from one list to the other, bringing the Done
            // heading with it the first time and taking the Processing one away the last.
            if !doneSteps.isEmpty {
                columnHeader(localized("ui.done"), showsCounts: true, columns: columns)
                ForEach(doneSteps) { step in
                    stepRow(step, isDone: true, columns: columns)
                }
            }
            if !processingSteps.isEmpty {
                columnHeader(localized("ui.processing"), showsCounts: doneSteps.isEmpty, columns: columns)
                ForEach(processingSteps) { step in
                    stepRow(step, isDone: false, columns: columns)
                }
            }
        }
    }

    /// A sub-label over a group of rows.  The first one on screen also carries the names of
    /// the three number columns, which line up with every row beneath it.
    private func columnHeader(_ title: String, showsCounts: Bool, columns: ProcessingColumns) -> some View {
        HStack(spacing: 12) {
            Text(title)
              .font(.subheadline)
              .foregroundColor(.gray)
              .frame(width: columns.name, alignment: .leading)
            Spacer()
            if showsCounts {
                etaColumn(localized("ui.time_left"), color: .gray, columns: columns)
                countColumns(localized("ui.queued"), localized("ui.running"), localized("ui.done"),
                             colors: [.gray, .gray, .gray], columns: columns)
            }
        }
          .padding(.top, 4)
    }

    private func countColumns(_ queued: String, _ running: String, _ done: String,
                              colors: [Color], columns: ProcessingColumns) -> some View {
        HStack(spacing: 0) {
            ForEach(Array([queued, running, done].enumerated()), id: \.offset) { index, text in
                Text(text)
                  .font(.caption)
                  .monospacedDigit()
                  .foregroundColor(colors[index])
                  .lineLimit(2)
                  .multilineTextAlignment(.trailing)
                  .fixedSize(horizontal: false, vertical: true)
                  .frame(width: columns.number, alignment: .trailing)
            }
        }
    }

    /// The frames the video has given up so far, in the same bar and count as the steps below.
    private func extractionRow(_ progress: FrameExtractionProgress, columns: ProcessingColumns) -> some View {
        let total = max(1, progress.total)
        let name = localized("ui.processing_step_extracting_video")
        return HStack(spacing: 12) {
            Text(name)
              .font(.callout)
              .foregroundColor(.white)
              .lineLimit(2)
              .fixedSize(horizontal: false, vertical: true)
              .frame(width: columns.name, alignment: .leading)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Rectangle().fill(queuedColor)
                    Rectangle().fill(doneColor)
                      .frame(width: geometry.size.width * CGFloat(progress.extracted) / CGFloat(total))
                }
                  .cornerRadius(4)
            }
              .frame(height: 14)
            etaColumn(progress.isComplete ? "" : etaText(progress.estimatedSecondsRemaining), columns: columns)
            Text(localized("ui.n_of_m_complete", progress.extracted, progress.total))
              .font(.caption)
              .monospacedDigit()
              .foregroundColor(.white)
              .lineLimit(2)
              .fixedSize(horizontal: false, vertical: true)
              .frame(width: columns.count, alignment: .trailing)
        }
          .contentShape(Rectangle())
          .help(name)
          .accessibilityIdentifier("processing.extraction")
    }

    private func stepRow(_ step: ProcessingStepProgress, isDone: Bool, columns: ProcessingColumns) -> some View {
        HStack(spacing: 12) {
            // Two lines because these are translated, and no single-line column this
            // panel can afford would hold every language's version of every name.
            Text(step.type.stepName)
              .font(.callout)
              .foregroundColor(!step.hasWork ? .gray : isDone ? settledColor : .white)
              .lineLimit(2)
              .fixedSize(horizontal: false, vertical: true)
              .frame(width: columns.name, alignment: .leading)

            stepBar(step)

            etaColumn(isDone ? "" : etaText(estimates[step.type]), columns: columns)

            // A step with no operations is only ever on screen while the plan is still
            // being worked out — once it is, `ProcessingSteps.visible` drops it — so this
            // says "not known yet", which no wording says as plainly as leaving it out.
            if step.hasWork {
                // A column goes quiet when it has nothing to say: nothing queued, nothing
                // running, or everything done.
                let total = step.queued + step.running + step.completed
                countColumns("\(step.queued)", "\(step.running)", "\(step.completed)",
                             colors: [step.queued == 0 ? settledColor : .white,
                                      step.running == 0 ? settledColor : .white,
                                      step.completed == total ? settledColor : .white],
                             columns: columns)
            } else {
                Text("—")
                  .font(.caption)
                  .foregroundColor(.gray)
                  .frame(width: columns.count, alignment: .trailing)
            }
        }
          // Over the whole row, gaps included, rather than over the label alone: the bar
          // is the part of the row the eye is on, and it is the part being explained.
          .contentShape(Rectangle())
          .help(helpText(for: step))
    }

    /// The name first, because the label beside a long translated name may be truncated,
    /// and then what the step is and what it costs.
    private func helpText(for step: ProcessingStepProgress) -> String {
        let help = step.type.stepHelp
        return help.isEmpty ? step.type.stepName : "\(step.type.stepName)\n\n\(help)"
    }

    /// Done, then running, then whatever is still queued as the track behind them — the
    /// same three colours the left panel's frame progress bar uses for the same three
    /// meanings.
    private func stepBar(_ step: ProcessingStepProgress) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Rectangle()
                  .fill(queuedColor)
                HStack(spacing: 0) {
                    Rectangle()
                      .fill(doneColor)
                      .frame(width: width * step.doneFraction)
                    Rectangle()
                      .fill(runningColor)
                      .frame(width: width * step.runningFraction)
                }
            }
              .cornerRadius(4)
        }
          .frame(height: 14)
    }
}

/// The circled "i" that asks for the explanation of the steps; the same button as
/// `AlignmentInfoButton`, with its own tooltip.
struct StepsInfoButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "info.circle")
        }
          .buttonStyle(.borderless)
          .foregroundColor(.gray)
          .help(localized("ui.steps_info_help"))
    }
}

/// What each step the panel shows does, and which earlier step's results it relies on and why.
struct StepsInfoContent: View {
    let info: ProcessingStepsInfo
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(localized("ui.steps_info_title"))
              .font(.title2)
            WorkflowStrip()
            Text(info.intro)
              .fixedSize(horizontal: false, vertical: true)
            Text(info.subtitle)
              .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(info.entries) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.name)
                              .font(.headline)
                            Text(entry.what)
                              .fixedSize(horizontal: false, vertical: true)
                            Text(entry.needs)
                              .font(.caption)
                              .foregroundColor(.secondary)
                              .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                  .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button(localized("ui.done"), action: close)
                  .keyboardShortcut(.defaultAction)
            }
        }
          .padding(24)
    }
}

/// `StepsInfoContent` as a card over a dimmed backdrop, drawn on top of the processing modal
/// the way `AlignmentInfoOverlay` is.
struct StepsInfoOverlay: View {
    let info: ProcessingStepsInfo
    let close: () -> Void

    var body: some View {
        ZStack {
            Rectangle()
              .fill(Color.black.opacity(0.5))
              .contentShape(Rectangle())
              .onTapGesture(perform: close)
            StepsInfoContent(info: info, close: close)
              .frame(width: 560)
              .frame(maxHeight: 640)
              .background(Color(white: 0.22))
              .environment(\.colorScheme, .dark)
              .cornerRadius(14)
              .shadow(radius: 24)
        }
    }
}


/// Which picture the Processing heading shows: the robot with its gear turning, or (Reduce Motion) the still robot.
enum ProcessingArt: Equatable {
    case still
    case animated
}

/// Where the big gear sits in the 56 pt box and how fast it turns. Measured from art_process (PR-1) after lining
/// it up with art_process_body (PR-5a): both masters share one scale and top-left corner, so the body is drawn at
/// the box's top-left corner at its own size, and the gear's hub and diameter are fractions of the box.
/// The desktop's `ProcessingRobot` holds the same numbers.
enum ProcessingRobot {
    static let box: CGFloat = 56
    static let hubX: CGFloat = 0.698
    static let hubY: CGFloat = 0.677
    /// The gear's diameter in points (0.514 of the box, rounded as ArtImage rounds a fitted size).
    static let gearSize: CGFloat = 29
    static let secondsPerTurn: Double = 4
}

/// Reduce Motion shows the still robot; otherwise the gear turns.
func processingArt(reduceMotion: Bool) -> ProcessingArt {
    reduceMotion ? .still : .animated
}

/// The Processing heading's robot in a fixed 56 pt box. Its animation state is local, so a turn redraws
/// only this view and not the rows below. The gear turns while the window is up (appear to disappear).
struct ProcessingRobotView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spin = false

    var body: some View {
        Group {
            switch processingArt(reduceMotion: reduceMotion) {
            case .still:
                ArtImage(.process)
            case .animated:
                let box = ProcessingRobot.box
                let d = ProcessingRobot.gearSize
                ZStack(alignment: .topLeading) {
                    ArtImage(.processBody)
                    ArtImage(.processGear, fitting: d)
                      .frame(width: d, height: d)
                      .rotationEffect(.degrees(spin ? 360 : 0))
                      .offset(x: box * ProcessingRobot.hubX - d / 2,
                              y: box * ProcessingRobot.hubY - d / 2)
                }
                .onAppear {
                    withAnimation(.linear(duration: ProcessingRobot.secondsPerTurn).repeatForever(autoreverses: false)) {
                        spin = true
                    }
                }
                .onDisappear {
                    withAnimation(nil) { spin = false }
                }
            }
        }
        .frame(width: ProcessingRobot.box, height: ProcessingRobot.box, alignment: .topLeading)
    }
}


/// Where the heading's thumbnail box sits, for the test that it does not move.
struct ProcessingThumbnailFrameKey: PreferenceKey {
    static var defaultValue: CGRect { .zero }
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// Which picture the heading's thumbnail shows.  A new frame's picture is loaded first and only
/// then replaces the one on screen, so the box never goes empty between two frames.  A new
/// picture replaces the shown one at most every `minimumSwap` seconds.
/// The desktop's `ThumbnailSwap` does the same.
@MainActor @Observable
final class ProcessingThumbnailSwap {
    /// The picture on screen; nil only until the first one has loaded.
    private(set) var shown: NSImage?

    @ObservationIgnored private let minimumSwap: TimeInterval
    @ObservationIgnored private let retryDelay: TimeInterval
    @ObservationIgnored private let load: @MainActor (URL) async -> NSImage?
    @ObservationIgnored private var lastSwap = Date.distantPast
    @ObservationIgnored private var requested = 0
    @ObservationIgnored private var applied = 0

    /// Tries at a picture that will not load (its file may not be written yet).
    static let attempts = 5

    init(minimumSwap: TimeInterval = ProcessingFrameThumbnail.minimumSwap,
         retryDelay: TimeInterval = 2,
         load: @escaping @MainActor (URL) async -> NSImage? = ProcessingThumbnailSwap.loadFromFrameImageLoader)
    {
        self.minimumSwap = minimumSwap
        self.retryDelay = retryDelay
        self.load = load
    }

    static func loadFromFrameImageLoader(_ url: URL) async -> NSImage? {
        let entry = FrameImageLoader.shared.request(path: url.path)
        await entry.settled()
        if case .loaded(let image) = entry.phase { return image }
        return nil
    }

    /// Shows the picture at `url` once it is loaded; nil keeps what is on screen.  Cancelling the
    /// calling task ends the waiting, but a picture already loading is still shown if nothing
    /// newer has been, so frames finishing faster than they load cannot starve the thumbnail.
    func show(_ url: URL?) async {
        guard let url else { return }
        requested += 1
        let generation = requested
        if shown != nil {
            let wait = minimumSwap - Date().timeIntervalSince(lastSwap)
            if wait > 0 {
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                if Task.isCancelled { return }
            }
        }
        for attempt in 1...Self.attempts {
            if let picture = await load(url) {
                guard generation > applied else { return }
                applied = generation
                shown = picture
                lastSwap = Date()
                return
            }
            if attempt == Self.attempts { return }
            try? await Task.sleep(nanoseconds: UInt64(retryDelay * 1_000_000_000))
            if Task.isCancelled { return }
        }
    }
}

/// A loop over the pictures of the longest run of finished frames, which grows as frames finish.
/// Costs little beside a run: pictures are decoded at thumbnail size, one at a time, at most
/// every `loadInterval`, on a low-priority task, and no more than `capacity` are held.  They do
/// not go through `FrameImageLoader`, which keeps full-size pictures.
/// The desktop's `Flipbook` does the same.
@MainActor @Observable
final class ProcessingFlipbook {
    nonisolated static let framesPerSecond = 12
    nonisolated static let capacity = 120
    nonisolated static let loadInterval: TimeInterval = 0.25
    /// Tries at a picture that will not load.
    nonisolated static let attempts = 5
    /// The longer side of a decoded picture: the 96 pt box at 2x.
    nonisolated static let pixelSize = 192

    /// The loop's current picture; nil until two have loaded, since one picture is no loop.
    private(set) var shown: NSImage?

    @ObservationIgnored private var segment: [URL] = []
    @ObservationIgnored private var pictures: [URL: NSImage] = [:]
    @ObservationIgnored private var failures: [URL: (count: Int, at: Date)] = [:]
    @ObservationIgnored private var current: URL?

    @ObservationIgnored private let retryDelay: TimeInterval
    @ObservationIgnored private let load: @MainActor (URL) async -> NSImage?
    @ObservationIgnored private let sleep: @MainActor (TimeInterval) async throws -> Void

    init(retryDelay: TimeInterval = 2,
         load: @escaping @MainActor (URL) async -> NSImage? = ProcessingFlipbook.loadSmall,
         sleep: @escaping @MainActor (TimeInterval) async throws -> Void = {
             try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000))
         })
    {
        self.retryDelay = retryDelay
        self.load = load
        self.sleep = sleep
    }

    /// How many pictures are held.
    var loadedCount: Int { pictures.count }

    static func loadSmall(_ url: URL) async -> NSImage? {
        await Task.detached(priority: .utility) { decodeSmall(url) }.value
    }

    /// The picture at `url` decoded straight to thumbnail size.
    nonisolated static func decodeSmall(_ url: URL) -> NSImage? {
        let options: [CFString: Any] = [
          kCGImageSourceThumbnailMaxPixelSize: pixelSize,
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    /// The pictures to loop, in frame order.  Those that left are dropped.
    func setSegment(_ urls: [URL]) {
        segment = Array(urls.suffix(Self.capacity))
        let wanted = Set(segment)
        pictures = pictures.filter { wanted.contains($0.key) }
        failures = failures.filter { wanted.contains($0.key) }
        if let current, !wanted.contains(current) { self.current = nil }
        publish()
    }

    /// Loads the first picture of the segment that is missing and due; false when none is.
    @discardableResult
    func loadNext() async -> Bool {
        let now = Date()
        guard let url = segment.first(where: { url in
            guard pictures[url] == nil else { return false }
            guard let failed = failures[url] else { return true }
            return failed.count < Self.attempts && now.timeIntervalSince(failed.at) >= retryDelay
        }) else { return false }
        let picture = await load(url)
        // it may have left the segment while it was loading
        guard segment.contains(url) else { return true }
        if let picture {
            pictures[url] = picture
            failures[url] = nil
            publish()
        } else {
            failures[url] = ((failures[url]?.count ?? 0) + 1, Date())
        }
        return true
    }

    /// Moves on to the next loaded picture, in frame order, wrapping.
    func advance() {
        let loaded = segment.filter { pictures[$0] != nil }
        guard loaded.count >= 2 else { return }
        let index = current.flatMap { loaded.firstIndex(of: $0) }
        current = loaded[index.map { ($0 + 1) % loaded.count } ?? 0]
        publish()
    }

    private func publish() {
        var picture: NSImage?
        if pictures.count >= 2 {
            if current.flatMap({ pictures[$0] }) == nil {
                current = segment.first { pictures[$0] != nil }
            }
            picture = current.flatMap { pictures[$0] }
        }
        if picture !== shown { shown = picture }
    }

    /// Loads and plays until the calling task is cancelled; does nothing unless `playing`.
    func run(playing: Bool) async {
        guard playing else { return }
        async let loading: Void = loadPictures()
        async let playback: Void = play()
        _ = await (loading, playback)
    }

    private func loadPictures() async {
        while !Task.isCancelled {
            await loadNext()
            do { try await sleep(Self.loadInterval) } catch { return }
        }
    }

    private func play() async {
        while !Task.isCancelled {
            do { try await sleep(1 / TimeInterval(Self.framesPerSecond)) } catch { return }
            advance()
        }
    }
}

/// Tells whether any of the window this sits in can be seen: false while it is minimized, hidden
/// or entirely covered.  Says nothing until there is something to say.
struct WindowShowingReader: NSViewRepresentable {
    @Binding var showing: Bool

    func makeNSView(context: Context) -> Observer { Observer() }

    func updateNSView(_ view: Observer, context: Context) {
        view.report = { showing = $0 }
    }

    final class Observer: NSView {
        var report: ((Bool) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            NotificationCenter.default.addObserver(
              self, selector: #selector(occlusionChanged),
              name: NSWindow.didChangeOcclusionStateNotification, object: window)
            // put up in a window that is already out of sight: no change will announce that
            if window.isMiniaturized || NSApplication.shared.isHidden {
                DispatchQueue.main.async { [weak self] in self?.report?(false) }
            }
        }

        @objc private func occlusionChanged() {
            guard let window else { return }
            report?(window.occlusionState.contains(.visible))
        }
    }
}

/// The newest finished frame, or a loop of the finished frames, 96 x 64, aspect fit with 4 pt
/// corners.  A click switches between the two.  The box is always there, empty until the first
/// picture has loaded.  A new newest frame replaces the picture at most every `minimumSwap`
/// seconds, so a run finishing frames quickly does not flicker.  Nothing is loaded or played
/// while the window is out of sight.
struct ProcessingFrameThumbnail: View {
    static let minimumSwap: TimeInterval = 2
    static let size = CGSize(width: 96, height: 64)

    let url: URL?
    var flipbookURLs: [URL] = []
    var showsFlipbook: Binding<Bool> = .constant(true)

    @State private var swap = ProcessingThumbnailSwap()
    @State private var flipbook = ProcessingFlipbook()
    @State private var windowShowing = true

    var body: some View {
        Group {
            if let shown = (showsFlipbook.wrappedValue ? flipbook.shown : nil) ?? swap.shown {
                Image(nsImage: shown)
                  .resizable()
                  .aspectRatio(contentMode: .fit)
            } else {
                Color.clear
            }
        }
          .frame(width: Self.size.width, height: Self.size.height)
          .clipShape(RoundedRectangle(cornerRadius: 4))
          .contentShape(Rectangle())
          .onTapGesture { showsFlipbook.wrappedValue.toggle() }
          .help(localized("ui.processing_thumbnail_help"))
          .accessibilityElement()
          .accessibilityIdentifier("processing.thumbnail")
          .accessibilityAddTraits(.isButton)
          .accessibilityAction { showsFlipbook.wrappedValue.toggle() }
          .background(WindowShowingReader(showing: $windowShowing))
          .onChange(of: flipbookURLs, initial: true) { _, urls in flipbook.setSegment(urls) }
          .task(id: windowShowing ? url : nil) { await swap.show(windowShowing ? url : nil) }
          .task(id: showsFlipbook.wrappedValue && windowShowing) {
              await flipbook.run(playing: showsFlipbook.wrappedValue && windowShowing)
          }
    }
}
