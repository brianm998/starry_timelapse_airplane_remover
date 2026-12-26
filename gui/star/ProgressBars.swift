import SwiftUI
import StarCore

// progress bars for loading indications

struct ProgressBars: View {
    @Environment(ImageSequenceViewModel.self) var viewModel: ImageSequenceViewModel

    var body: some View {
        VStack {
            if viewModel.loadingOutliers {
                HStack {
                    Text(localized("ui.loading_outliers_for_this_frame"))
                      .foregroundColor(.white)
                    Spacer()
                    ProgressView()
                      .colorScheme(.dark)
                      .progressViewStyle(.linear)
                      .frame(maxWidth: .infinity)
                }
                  .showsSystemCursorOverHorizonPainter()
            }

            if viewModel.loadingAllOutliers {
                HStack {
                    Text(localized("ui.loading_outlier_groups"))
                      .foregroundColor(.white)
                    Spacer()
                    ProgressView(value: viewModel.outlierLoadingProgress)
                }
                  .showsSystemCursorOverHorizonPainter()
            }
        }
          .frame(maxHeight: .infinity, alignment: .bottom)
          .opacity(0.6)
    }
}
