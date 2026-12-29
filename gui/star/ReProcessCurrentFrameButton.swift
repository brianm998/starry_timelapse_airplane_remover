import SwiftUI
import StarCore
import logging

struct ReProcessCurrentFrameButton: View {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel

    var body: some View {
        Group {
            Button(action: action) {
                Text(localized("ui.re_process_this_frame_from_the_start"))
            }
              .help(localized("ui.re_process_this_frame_from_the_start"))
        }
    }

    private func action() {
        Task { await viewModel.reprocessCurrentFrameFromStart() }
    }
}
