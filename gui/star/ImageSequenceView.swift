import SwiftUI
import StarCore


// the main view of an image sequence 
// user can scrub, play, edit frames, etc

struct ImageSequenceView: View {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel
    
    var body: some View {
        @Bindable var viewModel = viewModel
        return ZStack {
            VStack {
                HStack(spacing: 0) {
                    if viewModel.interactionMode == .edit {
                        // left panel with processing controls
                        LeftPanel()
                    } else if viewModel.interactionMode == .grid {
                        // left panel with view mode selector
                        GridLeftPanel()
                    }

                    switch viewModel.interactionMode {
                    case .grid:
                        // full-width grid of thumbnails
                        GridView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                    case .scrub, .edit:
                        ZStack(alignment: .center) {
                            // selected frame
                            FrameView()
                              .frame(maxWidth: .infinity, alignment: .center)

                            // show progress bars on top of the image at the bottom
                            ProgressBars()
                        }
                    }

                    if viewModel.interactionMode == .edit {
                        // right panel with editing tools
                        RightPanel()
                    } else if viewModel.interactionMode == .grid {
                        // right panel with frame info
                        GridRightPanel()
                    }
                }

                // show left-panel collapse button in grid mode when panel is hidden
                if viewModel.interactionMode == .grid,
                   !viewModel.rightPanelShowing
                {
                    HStack {
                        Spacer()
                        Button {
                            viewModel.rightPanelShowing = true
                        } label: {
                            Image(systemName: "chevron.left")
                                .foregroundColor(.white)
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 8)
                    }
                }

                Spacer()
                // buttons below the selected frame
                BottomControls()

                if (viewModel.interactionMode == .edit || viewModel.interactionMode == .grid),
                   viewModel.showFilmstrip
                {
                    Spacer().frame(maxHeight: 30)
                    // the filmstrip at the bottom
                    FilmstripView()
                      .frame(maxWidth: .infinity)
                      .transition(.slide)
                    Spacer().frame(minHeight: 15, maxHeight: 25)
                }

                // how far extracting the video has got, while it is
                ExtractionProgressStripView()

                // scrub slider at the bottom (not needed in grid mode)
                if viewModel.imageSequenceSize > 0,
                   viewModel.interactionMode != .grid
                {
                    ScrubSliderView()
                }
            }
              .frame(maxWidth: .infinity, maxHeight: .infinity)
              .padding([.bottom, .leading, .trailing])
              .background(viewModel.backgroundColor)

            TabCatcher { viewModel.toggleSidePanels() }
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
        // Attached here, on the view every interaction mode shows, so that no change of mode can close an open
        // dialog or leave one raised and unseen.  Ahead of `hotkeysEnabled`, which the sheets inherit.
          .modifier(SequenceSheets(viewModel: viewModel))
        // An overlay rather than another member of the `ZStack` above, so that the modal
        // cannot become part of this window's minimum size — the same reason the warning
        // banner in `ContentView` is one.  Conditioned on the run still being live, so a
        // run that finishes or is stopped takes the modal with it.
          .environment(\.hotkeysEnabled, !viewModel.isProcessingModalUp)
          .overlay {
              if viewModel.processingModalShowing,
                 viewModel.isProcessingFrames
              {
                  ProcessingModalView()
                    .showsSystemCursorOverHorizonPainter()
              }
          }
        // Also an overlay, for the same reason.  Stood down the moment a run starts, so the panel cannot
        // still be sitting over the frames describing a state its own button changed.
          .overlay {
              if viewModel.sequenceProgressModalShowing,
                 !viewModel.isProcessingFrames
              {
                  SequenceProgressModalView()
                    .showsSystemCursorOverHorizonPainter()
              }
          }
          .alert(localized("ui.error"), isPresented: $viewModel.showErrorAlert) {
              Button(localized("ui.ok")) {}
          } message: {
              Text(viewModel.errorMessage)
          }
        // The offer to send a corrected horizon.  Here, on the view every interaction mode shows, and not beside the
        // painter that raises it.  Only its own buttons dismiss it.
          .sheet(item: Binding(get: { viewModel.horizonSubmission.dialog }, set: { _ in })) { dialog in
              HorizonSubmissionPromptView(model: dialog)
          }
        // Asked after a reference horizon is painted over an already-processed sequence,
        // because saying yes puts a span of frames back through the pipeline.  Attached
        // here, and not in the painter's own toolbar or the right panel that opens it:
        // saving closes the painter, and an alert hung off a view that is going away goes
        // with it.  This view outlives both, and is not inside an interaction-mode branch.
        //
        // "Later" is the cancel role, so Escape lands on the answer that starts nothing.
          .alert(localized("ui.horizon_refinement_prompt_title"),
                 isPresented: Binding(
                   get: { viewModel.presentsRefinementPrompt },
                   // hidden under the submission prompt or the painter, the question is still owed
                   set: { shown in
                       if shown || viewModel.presentsRefinementPrompt {
                           viewModel.showHorizonRefinementPrompt = shown
                       }
                   }))
          {
              Button(localized("ui.horizon_refinement_later"), role: .cancel) {
                  viewModel.deferHorizonRefinement()
              }
              Button(localized("ui.horizon_refinement_now")) {
                  viewModel.reprocessHorizonsForUpdatedReferences()
              }
                .keyboardShortcut(.defaultAction)
          } message: {
              Text(viewModel.horizonRefinementPromptMessage)
          }
    }
}

/// The sheets of an open sequence.  A modifier of its own so the type checker can cope with the view's body.
private struct SequenceSheets: ViewModifier {
    @Bindable var viewModel: ImageSequenceViewModel

    func body(content: Content) -> some View {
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
