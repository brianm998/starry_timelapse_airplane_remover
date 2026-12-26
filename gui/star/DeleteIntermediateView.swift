import SwiftUI
import StarCore
import logging

/// "Delete the intermediate files? Frees N GB", asked once a video render has written its video.
///
/// `bytes` is what `RunCleanup` would free (the cli's plan: the working files, and for a video source the output frames and the
/// frames extracted from it); `removesFrames` says those frames are among it, which the prompt spells out because the sequence
/// then cannot be opened again, only the video imported again.
struct CleanupPrompt: Equatable {
    let videoPath: String
    let bytes: Int64
    let removesFrames: Bool

    var sizeText: String { UInt64(max(0, bytes)).humanReadableBytes }
}

/// Frames with no finished image that a written video does not have.
struct FramesLeftOut: Equatable {
    let missing: Int
    let total: Int

    var message: String { localized("ui.render_video_frames_left_out", missing, total) }
}

/// The work behind the prompt, over values so a test can run it on a temp tree.
enum IntermediateCleanup {

    /// The question to put up, or nil when the user said not to ask, or when there is nothing to free.
    static func prompt(config: Config, configPath: String, rendered: RunCleanup.Rendered, skipped: Bool) -> CleanupPrompt? {
        guard !skipped else { return nil }
        let plan = RunCleanup.plan(config: config, configPath: configPath, rendered: rendered)
        let bytes = RunCleanup.estimate(plan)
        guard bytes > 0 else { return nil }
        return CleanupPrompt(videoPath: rendered.videoPath, bytes: bytes,
                             removesFrames: RunCleanup.removesFrames(config, rendered: rendered))
    }

    struct Outcome: Equatable {
        var bytesFreed: Int64
        var removedFrames: Bool
        /// The first thing that could not be deleted; the rest was still tried.
        var error: String?
    }

    /// Deletes what the plan names and marks the saved config.  The sequence's own writers must be stopped first (see
    /// `ImageSequenceViewModel.deleteIntermediateData`).  Nothing is deleted from a frames folder that is still being filled.
    static func delete(config: Config, configPath: String, rendered: RunCleanup.Rendered) async -> Outcome {
        let plan = RunCleanup.plan(config: config, configPath: configPath, rendered: rendered)
        var outcome = Outcome(bytesFreed: RunCleanup.estimate(plan),
                              removedFrames: RunCleanup.removesFrames(config, rendered: rendered), error: nil)
        let failure: Error? = await Task.detached { () -> Error? in
            do { try RunCleanup.runAndMark(config: config, configPath: configPath, rendered: rendered) } catch { return error }
            return nil
        }.value
        if let failure {
            Log.w("could not remove every file after the render: \(failure)")
            outcome.removedFrames = false
            outcome.error = "\(failure)"
        }
        return outcome
    }
}

/// The question itself.  Return is Keep, so a stray key never deletes anything.
struct DeleteIntermediateView: View {
    let prompt: CleanupPrompt
    let delete: () -> Void
    let keep: () -> Void
    let keepAndStopAsking: () -> Void

    var body: some View {
        HStack {
            Space(width: 20)
            VStack(alignment: .leading, spacing: 12) {
                Space(height: 20)
                HStack(alignment: .top, spacing: 16) {
                    ArtImage(.done, fitting: 96)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(localized("ui.delete_intermediate_files"))
                          .font(.title2)
                        Text(localized("ui.delete_intermediate_files_frees", prompt.sizeText))
                          .font(.callout)
                          .fixedSize(horizontal: false, vertical: true)
                          .accessibilityIdentifier("cleanup.size")
                        if prompt.removesFrames {
                            Text(localized("ui.delete_intermediate_files_frames"))
                              .font(.callout)
                              .foregroundColor(.gray)
                              .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                HStack {
                    Button(localized("ui.don_t_ask_me_again"), action: keepAndStopAsking)
                      .help(localized("ui.keep_the_files_and_stop_asking_after_a_render"))
                      .accessibilityIdentifier("cleanup.never")
                    Spacer()
                    Button(localized("ui.delete"), action: delete)
                      .accessibilityIdentifier("cleanup.delete")
                    Button(localized("ui.keep"), action: keep)
                      .keyboardShortcut(.defaultAction)
                      .accessibilityIdentifier("cleanup.keep")
                }
                Space(height: 20)
            }
            .frame(minWidth: 420)
            Space(width: 20)
        }
    }
}

/// What the render sheet's Reveal and Dismiss do once the video is written, and whether a Delete came first.  The desktop client's
/// `AfterRender` (IntermediateCleanup.kt) says the same.
struct AfterRender: Equatable {
    let deleted: Bool
    let videoPath: String?

    /// The sequence's folders are gone, so closing the sheet closes the sequence.
    var closesSequence: Bool { deleted }
    /// The video itself is always what Reveal shows.
    var revealPath: String? { videoPath }
    /// Revealed only once the sequence has closed, or the window change takes Finder from the front.
    var revealsAfterClose: Bool { deleted }
    /// The cleaned-up panel is for opening a cleaned-up config later, never straight after Delete.
    var showsCleanedUpPanel: Bool { false }
}
