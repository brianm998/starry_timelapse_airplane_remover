import SwiftUI
import StarCore
import logging
import Combine

// controls on the bottom right of the screen,
// below the image frame and above the filmstrip and scrub bar

struct BottomRightView: View {
    static let gearSize: CGFloat = 28

    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel
    @Environment(FrameGraphViewModel.self) var frameGraphViewModel: FrameGraphViewModel
    @Environment(\.bottomBarLevel) var level: BottomBarLevel

    // stuff from harvester testing
    @State var harvesterCount: Int = 0
    @State var allOutlierGroupCount: Int = 0
    @State var allTotalOutlierProcessingTime: TimeInterval = 0
    @State var isolatedOutlierGroupCount: Int = 0
    @State var isolatedTotalOutlierProcessingTime: TimeInterval = 0

    // stuff from time testing
    @State var featureTime: TimeInterval = 0
    @State var classificationTime: TimeInterval = 0
    @State var outlierCount: Int = 0
    @State var frameCount: Int = 0
        
    var body: some View {
        
        HStack(spacing: BottomBarContent.spacing) {
            @Bindable var viewModel = viewModel

            if viewModel.interactionMode == .edit {

                if featureTime > 0,
                   classificationTime > 0
                {
                    VStack {
                        Text(localized("ui.n_outliers", outlierCount))
                          .foregroundColor(.orange)
                        Text(localized("ui.from_n_frames", frameCount))
                          .foregroundColor(.orange)
                    }
                    VStack {
                        let featureString = String(format: "%d", Int(featureTime))
                        Text(localized("ui.feature_time", featureString))
                          .foregroundColor(.orange)
                        let classificationString = String(format: "%d", Int(classificationTime))
                        Text(localized("ui.classification_time", classificationString))
                          .foregroundColor(.orange)
                    }
                }
                
                if harvesterCount > 0 {
                    VStack {
                        Text(localized("ui.n_harvesters_running", harvesterCount))
                          .foregroundColor(.orange)
                        HStack {
                            if allOutlierGroupCount > 0 {
                                VStack {
                                    Text(localized("ui.n_groups_processed", allOutlierGroupCount))
                                      .foregroundColor(.orange)
                                    let formatString = String(format: "%.2f", allTotalOutlierProcessingTime/Double(allOutlierGroupCount))
                                    Text(localized("ui.averaging_secs", formatString))
                                      .foregroundColor(.orange)
                                }
                            }
                            if isolatedOutlierGroupCount > 0 {
                                VStack {
                                    Text(localized("ui.n_groups_processed_isolated", isolatedOutlierGroupCount))
                                      .foregroundColor(.orange)
                                    let formatString = String(format: "%.2f", isolatedTotalOutlierProcessingTime/Double(isolatedOutlierGroupCount))
                                    Text(localized("ui.averaging_secs", formatString))
                                      .foregroundColor(.orange)
                                }
                            }
                        }
                    }
                }
                
                let frameView = viewModel.currentFrameView
                let content = BottomBarContent(viewModel)

                SavingAndLoadingIndicator(frameView: frameView)
                  .frame(minWidth: content.savingSlotWidth, alignment: .leading)
                  .bottomBarPart(.saving)

                if viewModel.isProcessingFrames {
                    ProgressView()
                      .colorScheme(.dark)
                    let number = frameGraphViewModel.numberOfFramesProcessingNow
                    ProcessingCount(number: number,
                                    words: localized("ui.n_frames_processing", number))
                    ProcessingStopButton()
                      .bottomBarPart(.stop)
                }

                // its slot is there with or without a state, so the row does not move as the frames change
                FrameStateReadout(state: frameView.frameState, slotWidth: content.stateSlotWidth)
                  .bottomBarPart(.state)

                /*

                 // XXX redo this with a better metrix
                 
                if frameView.frameObserver.starAlignmentResults != nil ||
                   frameView.frameObserver.earthAlignmentResults != nil
                {
                    Text(localized("ui.alignment"))
                      .foregroundColor(.white)
                }
                
                VStack(alignment: .trailing) {
                    if let results = frameView.frameObserver.starAlignmentResults {
                        Text(localized("ui.star_aligned_ratio", results.numberAligned.count, results.total))
                        .foregroundColor(results.numberAligned.count == results.total ? .white : .red)
                    }
                    if let results = frameView.frameObserver.earthAlignmentResults {
                        Text(localized("ui.earth_aligned_ratio", results.numberAligned.count, results.total))
                        .foregroundColor(results.numberAligned.count == results.total ? .white : .red)
                    }
                }
                 */

                OutlierCountsReadout(frameView: frameView)
                  .frame(minWidth: content.countsSlotWidth(level), alignment: .leading)

                Space(width: 5)

                ProcessingButtonsView()

                EditableFrameNumberView()
                  .bottomBarPart(.frameNumber)

                Button() {
                    withAnimation {
                        viewModel.shouldShowProcessingSettings = true
                    }
                } label: {
                    Text("⚙")
                      .font(.system(size: Self.gearSize))
                      .foregroundColor(.white)
                      .help(localized("ui.show_settings"))
                }
                  .buttonStyle(PlainButtonStyle())

                
                ExpandUpButton($viewModel.showFilmstrip)
            } else {
                // show current frame number on the side
                // but not when animating
                if viewModel.videoPlaying {
                    Text("")
                } else {
                    if viewModel.isProcessingFrames {
                        ProgressView()
                          .colorScheme(.dark)
                        ProcessingCount(number: viewModel.framesLeftToProcess,
                                        words: localized("ui.processing_n_more_frames", viewModel.framesLeftToProcess))
                        ProcessingStopButton()
                          .bottomBarPart(.stop)
                    }


                    EditableFrameNumberView()
                }
            }
        }
          .onAppear {
        /*
              Task {
                  await classificationTimingDataHolder.setCallback() { a, b, c, d in
                      Task { @MainActor in 
                          self.featureTime = a
                          self.classificationTime = b
                          self.outlierCount = c
                          self.frameCount = d
                      }
                  }
                  await frameDataHarvesterDataHolder.setCallback() { a, b, c, d, e in
                      Task { @MainActor in 
                          self.harvesterCount = a
                          self.allOutlierGroupCount = b
                          self.allTotalOutlierProcessingTime = c
                          self.isolatedOutlierGroupCount = d
                          self.isolatedTotalOutlierProcessingTime = e
                      }
                  }
              }
                  */
          }
          .onDisappear {
              Task {
                  //await classificationTimingDataHolder.setCallback(nil)
                  //await frameDataHarvesterDataHolder.setCallback(nil)
              }
          }
    }
}


/// How much of a run is left: the words at `full`, only the number, with the words as its tooltip, when tighter.
struct ProcessingCount: View {
    @Environment(\.bottomBarLevel) var level: BottomBarLevel

    let number: Int
    let words: String

    var body: some View {
        if level == .full {
            Text(words)
              .foregroundColor(.white)
        } else {
            Text("\(number)")
              .foregroundColor(.white)
              .help(words)
              .accessibilityLabel(words)
        }
    }
}

/// What the current frame is doing: "frame is ..." on one line in a slot of fixed width at `full`, a dot in the state's
/// colour when tighter.  Either way the whole text is the tooltip.
struct FrameStateReadout: View {
    @Environment(\.bottomBarLevel) var level: BottomBarLevel

    let state: FrameProcessingState?
    let slotWidth: CGFloat

    var body: some View {
        if level == .full {
            if let state {
                let words = localized("ui.frame_is_state", state.message)
                Text(words)
                  .foregroundColor(state.color)
                  .lineLimit(1)
                  .truncationMode(.tail)
                  .frame(width: slotWidth, alignment: .leading)
                  .help(words)
                  .accessibilityIdentifier("status.state")
            } else {
                Color.clear.frame(width: slotWidth, height: 1)
            }
        } else {
            if let state {
                let words = localized("ui.frame_is_state", state.message)
                Circle()
                  .fill(state.color)
                  .frame(width: BottomBarContent.dotSize, height: BottomBarContent.dotSize)
                  .help(words)
                  .accessibilityElement(children: .ignore)
                  .accessibilityLabel(words)
                  .accessibilityIdentifier("status.state")
            } else {
                Color.clear.frame(width: BottomBarContent.dotSize, height: 1)
            }
        }
    }
}

/// Saving and loading as one item: the number of edited frames on their way to disk beside a small icon, which is a
/// spinner while the frame's outlier views load.  The tooltip has a line for each thing going on.
struct SavingAndLoadingIndicator: View {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel

    let frameView: FrameViewModel

    var body: some View {
        let purgatory = viewModel.frameSaveQueue.purgatoryCount
        let waiting = viewModel.frameSaveQueue.pendingSavingCount
        let saving = viewModel.frameSaveQueue.savingCount
        let total = purgatory + waiting + saving
        let loading = frameView.loadingOutlierViews || frameView.loadingTrashViews

        var lines: [String] = []
        if purgatory > 0 { lines.append(localized("ui.n_frames_in_purgatory", purgatory)) }
        if waiting > 0 { lines.append(localized("ui.n_frames_waiting_to_save", waiting)) }
        if saving > 0 { lines.append(localized("ui.saving_n_frames", saving)) }
        if frameView.loadingOutlierViews { lines.append(localized("ui.loading_outlier_views")) }
        if frameView.loadingTrashViews { lines.append(localized("ui.loading_outlier_trash_views")) }
        let words = lines.joined(separator: "\n")
        let color: Color = saving > 0 ? .green : waiting > 0 ? .yellow : .purple

        return HStack(spacing: 2) {
            if loading {
                ProgressView()
                  .controlSize(.mini)
                  .colorScheme(.dark)
                  .tint(color)
            } else if total > 0 {
                Image(systemName: "square.and.arrow.down")
            }
            if total > 0 { Text("\(total)").fixedSize() }
        }
          .font(.system(size: BottomBarContent.indicatorFontSize))
          .foregroundColor(color)
          .help(words)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(words)
          .accessibilityHidden(lines.isEmpty)
    }
}

/// The frame's outlier counts in two short columns: will remove over will keep, then undecided over in trash (those two
/// only above zero).  Tighter than `full`, only the coloured numbers, with the words as their tooltips.
struct OutlierCountsReadout: View {
    @Environment(\.bottomBarLevel) var level: BottomBarLevel

    let frameView: FrameViewModel

    var body: some View {
        HStack(alignment: .top, spacing: BottomBarContent.countsColumnSpacing) {
            if let _ = frameView.outlierViews, frameView.cleanMethod.usesOutliers {
                let observer = frameView.frameObserver
                VStack(alignment: .leading, spacing: 0) {
                    if let number = observer.numberOfPositiveOutliers {
                        count("ui.n_will_remove", number, number == 0 ? .white : .red)
                          .accessibilityIdentifier("status.remove")
                          .bottomBarPart(.remove)
                    }
                    if let number = observer.numberOfNegativeOutliers {
                        count("ui.n_will_keep", number, number == 0 ? .white : .green)
                          .accessibilityIdentifier("status.keep")
                          .bottomBarPart(.keep)
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    if let number = observer.numberOfUndecidedOutliers, number > 0 {
                        count("ui.n_undecided", number, .orange)
                          .bottomBarPart(.undecided)
                    }
                    if let number = observer.numberOfTrashOutliers, number > 0 {
                        count("ui.n_in_trash", number, .yellow)
                          .bottomBarPart(.trash)
                    }
                }
            }
        }
          .font(.system(size: BottomBarContent.countFontSize))
    }

    @ViewBuilder private func count(_ key: String, _ number: Int, _ color: Color) -> some View {
        let words = localized(key, number)
        if level == .full {
            Text(words)
              .foregroundColor(color)
              .fixedSize()
        } else {
            Text("\(number)")
              .foregroundColor(color)
              .fixedSize()
              .help(words)
              .accessibilityLabel(words)
        }
    }
}

/// What the Stop button of the lower-right panel is: a red Stop while the run goes, a blue Resume while it is paused.
enum ProcessingStopRole: Equatable {
    case stop
    case resume

    static func current(isPaused: Bool) -> ProcessingStopRole { isPaused ? .resume : .stop }

    var labelKey: String { self == .stop ? "ui.stop" : "ui.resume" }
    var helpKey: String { self == .stop ? "ui.cancel_all_pending_processing_operations" : "ui.resume_processing_help" }
    var color: Color { self == .stop ? Color.red.opacity(0.8) : Color.blue }

    @MainActor func perform(on viewModel: ImageSequenceViewModel) {
        switch self {
        case .stop:   viewModel.stopProcessing()
        case .resume: viewModel.resumeProcessing()
        }
    }
}

struct ProcessingStopButton: View {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel

    var body: some View {
        let role = ProcessingStopRole.current(isPaused: viewModel.isPaused)
        Button {
            role.perform(on: viewModel)
        } label: {
            ProcessingStopLabel(role: role)
        }
          .buttonStyle(PlainButtonStyle())
          .help(localized(role.helpKey))
          .accessibilityIdentifier("processing.stop_or_resume")
    }
}

struct ProcessingStopLabel: View {
    let role: ProcessingStopRole

    var body: some View {
        Text(localized(role.labelKey))
          .foregroundColor(.white)
          .padding(.horizontal, 8)
          .padding(.vertical, 4)
          .background(role.color)
          .cornerRadius(6)
    }
}

/// "Process Frames" / "Show Progress" and "Render Video", which used to sit at the top of the
/// left panel.  The first is one button in two roles: while a run is going it is the only way
/// back to a processing modal that has been dismissed, and the frame counts must not disable it.
struct ProcessingButtonsView: View {
    /// The symbols the buttons show in place of their words when the bar is tight.
    static let processSymbol = "gearshape.2.fill"
    static let statusSymbol = "chart.bar.fill"
    static let renderSymbol = "film"

    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel
    @Environment(\.bottomBarLevel) var level: BottomBarLevel

    var role: ProcessingButtonRole {
        ProcessingButtonRole.current(
          isProcessingFrames: viewModel.isProcessingFrames,
          isRenderingVideo: viewModel.isRenderingVideo,
          unprocessedCount: viewModel.frameStateMap[.unprocessed]?.count ?? 0,
          horizonDetectedCount: viewModel.frameStateMap[.horizonDetected]?.count ?? 0,
          frameCount: viewModel.frames.count,
          pendingHorizonRefinement: viewModel.hasPendingHorizonRefinement
        )
    }

    var processButtonDisabled: Bool {
        if case .process(let enabled) = role { return !enabled }
        return false
    }

    var layout: ProcessingButtonsLayout {
        ProcessingButtonsLayout.current(
          isProcessingFrames: viewModel.isProcessingFrames,
          isRenderingVideo: viewModel.isRenderingVideo,
          completeCount: viewModel.frameStateMap[.complete]?.count ?? 0,
          frameCount: viewModel.frames.count,
          pendingHorizonRefinement: viewModel.hasPendingHorizonRefinement
        )
    }

    var body: some View {
        let role = self.role
        let layout = self.layout
        HStack {
            if layout.showsProcess {
                Button() {
                    switch role {
                    case .status:  viewModel.processingModalShowing = true
                    case .process: viewModel.shouldShowProcessingSettings = true
                    }
                } label: {
                    label(role == .status ? localized("ui.show_progress") : localized("ui.process_frames"),
                          symbol: role == .status ? Self.statusSymbol : Self.processSymbol)
                }
                  .accessibilityIdentifier("process.frames")
                  .disabled(processButtonDisabled)
                  .if(!processButtonDisabled) {
                      $0.buttonStyle(.borderedProminent)
                        .tint(.blue)
                  }
                  // an icon button reports a wider ideal size than it draws, which would leave a gap in the row
                  .fixedSize()
                  .help(role == .status
                          ? localized("ui.show_the_processing_status_again")
                          : localized("ui.choose_settings_and_process_these_frames"))
                  .bottomBarPart(.process)
            }

            if layout.showsRender {
                Button() {
                    viewModel.renderVideoSheetShowing = true
                } label: {
                    label(localized("ui.render_video"), symbol: Self.renderSymbol)
                }
                  .disabled(!layout.renderEnabled)
                  .if(layout.renderEnabled) {
                      $0.buttonStyle(.borderedProminent)
                        .tint(.blue)
                  }
                  .fixedSize()
                  // the words are on the button at `full`; an icon needs them as its tooltip
                  .help(level == .full ? "" : localized("ui.render_video"))
                  .bottomBarPart(.render)
            }
        }
    }

    /// A button's label: its words at `full`, an icon which says them when tighter.
    @ViewBuilder private func label(_ words: String, symbol: String) -> some View {
        if level == .full {
            Text(words)
        } else {
            Image(systemName: symbol)
              .accessibilityLabel(words)
        }
    }
}
