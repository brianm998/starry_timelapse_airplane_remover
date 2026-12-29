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
        
        HStack() {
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
                
                VStack(alignment: .trailing, spacing: 0) {
                    let numPurgatory = viewModel.frameSaveQueue.purgatoryCount
                    if numPurgatory > 0 {
                        Text(localized("ui.n_frames_in_purgatory", numPurgatory))
                          .foregroundColor(.purple)
                    }

                    let numPending = viewModel.frameSaveQueue.pendingSavingCount
                    if numPending > 0 {
                        Text(localized("ui.n_frames_waiting_to_save", numPending))
                          .foregroundColor(.yellow)
                    }
                    
                    let numSaving = viewModel.frameSaveQueue.savingCount
                    if numSaving > 0 {
                        Text(localized("ui.saving_n_frames", numSaving))
                          .foregroundColor(.green)
                    }
                }
                  .font(.system(size: BottomBarContent.countFontSize))

                if viewModel.isProcessingFrames {
                    ProgressView()
                      .colorScheme(.dark)
                    Text(localized("ui.n_frames_processing", frameGraphViewModel.numberOfFramesProcessingNow))
                      .foregroundColor(.white)
                    ProcessingStopButton()
                }

                if let frameState = frameView.frameState {

                    Text(localized("ui.frame_is_state", frameState.message))
                      .foregroundColor(frameState.color)
                      .accessibilityIdentifier("status.state")

                    Spacer()
                      .frame(maxWidth: 20)
                }

                VStack {
                    if frameView.loadingOutlierViews {
                        Text(localized("ui.loading_outlier_views"))
                          .foregroundColor(.green)
                    }
                    if frameView.loadingTrashViews {
                        Text(localized("ui.loading_outlier_trash_views"))
                          .foregroundColor(.orange)
                    }
                }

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
                
                VStack(spacing: 0) {
                    if let _ = frameView.outlierViews, frameView.cleanMethod.usesOutliers {
                        
                        if let numPositive = frameView.frameObserver.numberOfPositiveOutliers {
                            Text(localized("ui.n_will_remove", numPositive))
                              .foregroundColor(numPositive == 0 ? .white : .red)
                              .accessibilityIdentifier("status.remove")
                        }
                        if let numNegative = frameView.frameObserver.numberOfNegativeOutliers {
                            Text(localized("ui.n_will_keep", numNegative))
                              .foregroundColor(numNegative == 0 ? .white : .green)
                              .accessibilityIdentifier("status.keep")
                        }
                        if let numUndecided = frameView.frameObserver.numberOfUndecidedOutliers,
                           numUndecided > 0
                        {
                            Text(localized("ui.n_undecided", numUndecided))
                              .foregroundColor(.orange)
                        }
                        if let numTrash = frameView.frameObserver.numberOfTrashOutliers,
                           numTrash > 0
                        {
                            Text(localized("ui.n_in_trash", numTrash))
                              .foregroundColor(.yellow)
                        }
                    }
                }
                  .font(.system(size: BottomBarContent.countFontSize))
                  .frame(maxHeight: BottomBarRow.height)
                  .clipped()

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
                        Text(localized("ui.processing_n_more_frames", viewModel.framesLeftToProcess))
                          .foregroundColor(.white)
                        ProcessingStopButton()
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


/// The sheets of the bar's edit mode.  `BottomControls` attaches them outside its scroll view.
struct BottomBarSheets: ViewModifier {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel

    func body(content: Content) -> some View {
        @Bindable var viewModel = viewModel

        content
          .sheet(isPresented: $viewModel.multiChoiceSheetShowing) {
              if let multiChoiceOutlierView = viewModel.multiChoiceOutlierView {
                  MultiChoiceSheetView(isVisible: $viewModel.multiChoiceSheetShowing,
                                       multiChoicePaintType: $viewModel.multiChoicePaintType,
                                       multiChoiceType: $viewModel.multiChoiceType,
                                       frames: $viewModel.frames,
                                       currentIndex: $viewModel.currentIndex,
                                       number_of_frames: $viewModel.number_of_frames,
                                       multiChoiceOutlierView: multiChoiceOutlierView)
                    .onAppear { UITestTrace.note("multiChoice sheet appeared") }
              }
          }
          .sheet(isPresented: $viewModel.multiSelectSheetShowing) {
              MultiSelectSheetView(isVisible: $viewModel.multiSelectSheetShowing,
                                   multiSelectionType: $viewModel.multiSelectionType,
                                   multiSelectionRemovalType: $viewModel.multiSelectionRemovalType,
                                   frames: $viewModel.frames,
                                   currentIndex: $viewModel.currentIndex,
                                   selectionStart: $viewModel.selectionStart,
                                   selectionEnd: $viewModel.selectionEnd,
                                   number_of_frames: $viewModel.number_of_frames)
                .onAppear { UITestTrace.note("multiSelect sheet appeared") }
          }
          .sheet(isPresented: $viewModel.renderVideoSheetShowing) {
              RenderVideoSheetView(isVisible: $viewModel.renderVideoSheetShowing,
                                   viewModel: viewModel,
                                   autoStart: viewModel.renderVideoAutoStart,
                                   autoChoice: viewModel.renderVideoAutoChoice)
                .onDisappear {
                    // reset so a later manual open shows the choice view
                    viewModel.renderVideoAutoStart = false
                    viewModel.renderVideoAutoChoice = nil
                }
          }
          .sheet(isPresented: $viewModel.preProcessingRenderPromptShowing) {
              // Yes swaps the question for the render options inside this sheet, rather than dismissing one sheet and presenting another.
              if viewModel.preProcessingFlow.step == .choosingOptions {
                  PreProcessingRenderOptionsView(initial: viewModel.initialRenderChoice)
              } else {
                  PreProcessingRenderPromptView()
              }
          }
          .sheet(isPresented: $viewModel.postProcessingRenderPromptShowing) {
              PostProcessingRenderPromptView()
          }
          .sheet(isPresented: $viewModel.shouldShowProcessingSettings) {
              ProcessingSettingsView(viewModel: viewModel)
          }
          .sheet(isPresented: Binding(
                   get: { viewModel.presentsInitialInstructions },
                   // not while the submission prompt holds it back: that is not the user closing it
                   set: { shown in
                       if shown || !viewModel.isHorizonSubmissionPromptUp {
                           viewModel.shouldShowInitialInstructions = shown
                       }
                   })) {
              StartupView()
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
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel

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
                    Text(role == .status
                           ? localized("ui.show_progress")
                           : localized("ui.process_frames"))
                }
                  .accessibilityIdentifier("process.frames")
                  .disabled(processButtonDisabled)
                  .if(!processButtonDisabled) {
                      $0.buttonStyle(.borderedProminent)
                        .tint(.blue)
                  }
                  .help(role == .status
                          ? localized("ui.show_the_processing_status_again")
                          : localized("ui.choose_settings_and_process_these_frames"))
            }

            if layout.showsRender {
                Button() {
                    viewModel.renderVideoSheetShowing = true
                } label: {
                    Text(localized("ui.render_video"))
                }
                  .disabled(!layout.renderEnabled)
                  .if(layout.renderEnabled) {
                      $0.buttonStyle(.borderedProminent)
                        .tint(.blue)
                  }
            }
        }
    }
}
