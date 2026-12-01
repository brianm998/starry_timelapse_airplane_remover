import SwiftUI
import StarCore

/// A sequence whose config says its frames were deleted after rendering (`RunCleanup.State.framesDeleted`), shown in place of
/// opening it: there is no folder of frames to open, so `FrameSourceFactory.open` would only fail on it.
struct CleanedUpSequence: Equatable {
    let configPath: String
    let sequenceName: String
    /// The video the frames were extracted from, if the config names one.
    let sourceVideoPath: String?

    /// The video is still where it was, so it can be imported again.
    var canImportAgain: Bool {
        sourceVideoPath.map { FileManager.default.fileExists(atPath: $0) } ?? false
    }

    /// Nil unless the frames are gone: a sequence that only lost its working files opens as usual, with a banner.
    static func of(config: Config, configPath: String) -> CleanedUpSequence? {
        guard RunCleanup.State.of(config) == .framesDeleted else { return nil }
        return CleanedUpSequence(configPath: configPath, sequenceName: config.imageSequenceDirname,
                                 sourceVideoPath: config.sourceVideoPath)
    }

    /// The panel's buttons, left to right: a way out, then the ones that work (the video's, only while it is there).
    var actions: [SequenceProgressAction] {
        canImportAgain ? [.close, .revealVideo, .reimportVideo] : [.close]
    }
}

/// What a reopened, cleaned-up sequence says and offers.  Only actions that work: Close, Reveal Video, and Import Video Again.
struct CleanedUpSequenceView: View {
    let sequence: CleanedUpSequence
    let close: () -> Void
    let revealVideo: () -> Void
    let reimportVideo: () -> Void

    var body: some View {
        ZStack {
            Rectangle()
              .fill(Color.black.opacity(0.6))
              .contentShape(Rectangle())
              .onTapGesture { }

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 16) {
                    ArtImage(.done, fitting: 64)
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(localized("ui.where_this_sequence_left_off"))
                              .font(.title2)
                              .foregroundColor(.white)
                            Text(sequence.sequenceName)
                              .font(.caption)
                              .foregroundColor(.gray)
                              .lineLimit(2)
                              .truncationMode(.middle)
                        }
                        Text(localized("ui.frames_deleted_after_rendering"))
                          .font(.callout)
                          .foregroundColor(.white)
                          .fixedSize(horizontal: false, vertical: true)
                        Text(localized("ui.frames_deleted_after_rendering_detail"))
                          .font(.caption)
                          .foregroundColor(.gray)
                          .fixedSize(horizontal: false, vertical: true)
                        if sequence.sourceVideoPath != nil, !sequence.canImportAgain {
                            Text(localized("ui.the_original_video_is_missing"))
                              .font(.caption)
                              .foregroundColor(.gray)
                              .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                  .padding(20)
                Divider()
                HStack(spacing: 12) {
                    ForEach(sequence.actions, id: \.self) { action in
                        button(action)
                        if action == .close { Spacer() }
                    }
                }
                  .padding(20)
            }
              .frame(width: 480)
              .background(Color(white: 0.18))
              .cornerRadius(14)
              .shadow(radius: 24)
              .padding(20)
        }
    }

    @ViewBuilder
    private func button(_ action: SequenceProgressAction) -> some View {
        switch action {
        case .close:
            Button(localized("ui.close"), action: close)
              .accessibilityIdentifier("sequenceprogress.close")
        case .revealVideo:
            Button(localized("ui.reveal_video"), action: revealVideo)
              .accessibilityIdentifier("sequenceprogress.revealvideo")
        case .reimportVideo:
            Button(localized("ui.import_video_again"), action: reimportVideo)
              .keyboardShortcut(.defaultAction)
              .accessibilityIdentifier("sequenceprogress.reimportvideo")
        default:
            EmptyView()
        }
    }
}
