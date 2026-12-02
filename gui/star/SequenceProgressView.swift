import SwiftUI
import StarCore
import logging

/// The modal star puts up when a sequence is re-opened: how far the last run got, and the
/// one thing there is left to do about it — render the video if every frame is written,
/// finish the processing if not.
///
/// Presented as an `.overlay` on `ImageSequenceView` rather than as a `.sheet`, for two
/// reasons.  An overlay is sized by what it is attached to and reports nothing back, so
/// this panel can never become part of the window's minimum size — the mistake that once
/// let a hand-drawn alert grow the main window to 1452x3104 (see the note in
/// `ContentView`).  And the sheets are attached inside `BottomRightView`'s edit-mode
/// branch, which a re-opened sequence is not in: it opens in `.scrub`, where a `.sheet`
/// binding set here would flip a flag and show nothing.
///
/// This is only the wiring; everything drawn lives in `SequenceProgressPanel`, which takes
/// values rather than reading the view model and so can be rendered on its own.
struct SequenceProgressModalView: View {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel

    var body: some View {
        if let progress = viewModel.progressWhenOpened {
            SequenceProgressPanel(
              progress: progress,
              workingFilesDeleted: viewModel.workingFilesGone,
              finishProcessing: { viewModel.finishProcessingOpenedSequence() },
              renderWhenFinished: Binding(
                get: { viewModel.renderVideoAfterProcessing ?? false },
                set: { viewModel.setRenderVideoWhenProcessingFinishes($0) }),
              renderVideo: { viewModel.renderVideoForOpenedSequence() },
              openSettings: { viewModel.openSettingsForOpenedSequence() },
              dismiss: { viewModel.sequenceProgressModalShowing = false }
            )
        }
    }
}

/// The buttons along the bottom of the re-open modal, left to right.
enum SequenceProgressAction: Equatable {
    case close, settings, renderVideo, startProcessing, finishProcessing
    /// A cleaned-up sequence's: show the video the frames came from, or import it again (`CleanedUpSequenceView`).
    case revealVideo, reimportVideo

    /// The id the UI tests and the Gherkin steps find the button by (`gherkin/ui/ids.json`).
    var accessibilityIdentifier: String? {
        switch self {
        case .close: "sequenceprogress.close"
        case .settings: "sequenceprogress.settings"
        case .revealVideo: "sequenceprogress.revealvideo"
        case .reimportVideo: "sequenceprogress.reimportvideo"
        case .renderVideo, .startProcessing, .finishProcessing: nil
        }
    }
}

/// Everything the re-open modal draws, over values rather than over a view model.
struct SequenceProgressPanel: View {
    let progress: SequenceProgress
    /// The working files were deleted after a render but the frames are there: the counts below are of files that are gone on purpose.
    var workingFilesDeleted = false
    let finishProcessing: () -> Void
    /// "Render video when processing finishes", shown while there is processing left to do.
    @Binding var renderWhenFinished: Bool
    let renderVideo: () -> Void
    let openSettings: () -> Void
    let dismiss: () -> Void

    /// The footer's buttons, left to right: a way out, Settings, then the one action.
    /// Which action depends on whether there is anything left to process — offering a
    /// render of a sequence with unwritten frames would offer a video with holes in it.
    /// Settings is there in every state, so the settings can be changed before a partly
    /// processed run is finished as well as before a finished one is rendered.
    static func footerActions(for progress: SequenceProgress) -> [SequenceProgressAction] {
        let action: SequenceProgressAction =
          progress.isComplete ? .renderVideo
          : progress.isUntouched ? .startProcessing
          : .finishProcessing
        return [.close, .settings, action]
    }

    /// Whether the "Render video when processing finishes" checkbox is up: only beside Start or Finish Processing.
    static func showsRenderWhenFinished(for progress: SequenceProgress) -> Bool {
        let actions = footerActions(for: progress)
        return actions.contains(.startProcessing) || actions.contains(.finishProcessing)
    }

    /// The same width as `ProcessingModalPanel`, and for the same reason: it holds the
    /// widest word of every translated heading and step name, and the two panels stack the
    /// same rows.
    static func width(for steps: [ProcessingStepProgress]) -> CGFloat {
        ProcessingModalPanel<EmptyView, EmptyView>.width(steps: steps, extraction: false)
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
                // The plain content first so the panel hugs it, falling through to
                // something that scrolls only on a window too short to hold the rows —
                // a `ScrollView` on its own takes every point it is offered and would
                // leave the content huddled at the top of a full-height panel.
                ViewThatFits(in: .vertical) {
                    content
                    ScrollView { content }
                }
                Divider()
                if Self.showsRenderWhenFinished(for: progress) {
                    renderWhenFinishedToggle
                }
                footer
            }
              // Width fixed, height whatever the content comes to.  No `maxHeight`: that
              // stretches the panel to the height it was offered and leaves the content
              // floating in the middle of it.
              .frame(width: Self.width(for: progress.steps))
              .background(Color(white: 0.18))
              .cornerRadius(14)
              .shadow(radius: 24)
              .padding(20)
        }
    }

    /// The same rows the processing modal draws, measuring the same steps — but with every
    /// finished frame at the `alreadyDone` end of its bar, since none of this is work that
    /// a run in front of the user did.
    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            if workingFilesDeleted {
                Text(localized("ui.working_files_deleted_after_rendering"))
                  .font(.callout)
                  .foregroundColor(.gray)
                  .fixedSize(horizontal: false, vertical: true)
                  .accessibilityIdentifier("sequenceprogress.workingfilesgone")
            }
            ProcessingStepsView(steps: progress.steps)
        }
          .padding(20)
          .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Which sequence this is, then how far it got — two pairs rather than four evenly
    /// spaced lines, so the caption under each line reads as belonging to it.
    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            ArtImage(Self.progressArt(for: progress), fitting: 64)
            headerText
        }
          .padding(20)
          .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The robot beside the header, following the same decision as `statusText`.
    static func progressArt(for progress: SequenceProgress) -> StarArt {
        if progress.isComplete {
            .done
        } else if progress.needsRebuild {
            .rebuilding
        } else {
            .review
        }
    }

    private var headerText: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(localized("ui.where_this_sequence_left_off"))
                  .font(.title2)
                  .foregroundColor(.white)

                // The sequence's own name, because Open Recent is a list of paths and it
                // is entirely possible to have opened the wrong one.
                Text(progress.sequenceName)
                  .font(.caption)
                  .foregroundColor(.gray)
                  .lineLimit(2)
                  .truncationMode(.middle)
                  .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(statusText)
                  .font(.callout)
                  .foregroundColor(progress.isComplete ? .green : .white)
                  .fixedSize(horizontal: false, vertical: true)

                Text(localized("progress.frames_complete",
                               progress.framesComplete,
                               progress.frameCount))
                  .font(.caption)
                  .monospacedDigit()
                  .foregroundColor(.gray)
            }
        }
          .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statusText: String {
        if progress.isComplete {
            localized("ui.processing_complete")
        } else if progress.needsRebuild {
            localized("ui.this_sequence_needs_rebuilding")
        } else if progress.isUntouched {
            localized("ui.this_sequence_has_not_been_processed_yet")
        } else {
            localized("ui.this_sequence_is_partly_processed")
        }
    }

    private var renderWhenFinishedToggle: some View {
        Toggle(isOn: $renderWhenFinished) {
            Text(localized("ui.render_video_when_processing_finishes"))
              .foregroundColor(.white)
              .fixedSize(horizontal: false, vertical: true)
        }
          .toggleStyle(.checkbox)
          .help(localized("ui.render_video_when_processing_finishes_help"))
          .frame(maxWidth: .infinity, alignment: .trailing)
          .padding([.horizontal, .top], 20)
    }

    /// Built from `footerActions(for:)`, so what the tests read is what is drawn.
    private var footer: some View {
        HStack(spacing: 12) {
            ForEach(Self.footerActions(for: progress), id: \.self) { action in
                footerButton(action)
                if action == .close { Spacer() }
            }
        }
          .padding(20)
    }

    @ViewBuilder
    private func footerButton(_ action: SequenceProgressAction) -> some View {
        switch action {
        case .close:
            Button(localized("ui.close"), action: dismiss)
              .accessibilityIdentifier("sequenceprogress.close")
              .help(localized("ui.close_this_and_go_to_the_frames"))
        case .settings:
            // A plain button: Return stays with the action to its right.
            Button(localized("ui.settings"), action: openSettings)
              .accessibilityIdentifier("sequenceprogress.settings")
              .help(localized("ui.processing_settings"))
        case .renderVideo:
            Button(localized("ui.render_video"), action: renderVideo)
              .keyboardShortcut(.defaultAction)
              .help(localized("ui.render_all_frames_of_this_sequence_with"))
        case .startProcessing, .finishProcessing:
            Button(action == .startProcessing
                     ? localized("ui.start_processing")
                     : localized("ui.finish_processing"),
                   action: finishProcessing)
              .keyboardShortcut(.defaultAction)
              .help(localized("ui.process_the_frames_that_are_not_finished"))
        case .revealVideo, .reimportVideo:
            // only the cleaned-up panel has these (`CleanedUpSequenceView`)
            EmptyView()
        }
    }
}
